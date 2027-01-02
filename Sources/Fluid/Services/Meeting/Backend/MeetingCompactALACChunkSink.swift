import AudioToolbox
@preconcurrency import AVFoundation
import CoreMedia
import CryptoKit
import Darwin
import Foundation

/// Compact lossless meeting capture sink.
///
/// Accepts native Float32 PCM `CMSampleBuffer`s of any supported channel count and sample rate
/// (e.g., 3-ch 96 kHz microphones or 2-ch 48 kHz application audio), mono-mixes and resamples
/// them to 16 kHz mono (the native rate of FluidAudio / Parakeet ASR and Sortformer diarization),
/// and writes 16-bit Apple Lossless (ALAC) inside a `.caf` container.
///
/// Because ALAC in CAF is frame-exact with zero codec priming delay, downstream manifest
/// verification, random-access span materialization, and playback stay exact while cutting active
/// two-track recording storage from ~5.3 GB/hr down to ~35–75 MB/hr.
final nonisolated class MeetingCompactALACChunkSink: MeetingAudioChunkSink, @unchecked Sendable {
    static let targetSampleRate: Double = 16_000
    static let targetChannelCount: Int = 1

    private enum State { case idle, open, finalized, cancelled }
    private struct Paths { let final: URL; let partial: URL }
    private struct Identity { let dev: dev_t; let ino: ino_t; let size: off_t }

    private let sessionDirectory: URL
    private var state: State = .idle
    private var audioFile: AVAudioFile?
    private var paths: Paths?
    private var inputContract: MeetingPCMFormatContract?
    private var inputRate: Double = 0
    private var inputChannels: UInt32 = 0
    private var monoInputFormat: AVAudioFormat?
    private var outputFormat: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var writtenOutputFrames: Int64 = 0
    private var poisoned = false

    var partialRelativeFilePath: String? {
        guard let partial = self.paths?.partial else { return nil }
        let root = self.sessionDirectory.path.hasSuffix("/") ? self.sessionDirectory.path : self.sessionDirectory.path + "/"
        guard partial.path.hasPrefix(root) else { return nil }
        return String(partial.path.dropFirst(root.count))
    }

    init(sessionDirectory: URL) {
        self.sessionDirectory = sessionDirectory.standardizedFileURL
    }

    func begin(relativeFilePath: String, format: AVAudioFormat) throws {
        let contract: MeetingPCMFormatContract
        do {
            contract = try MeetingPCMFormatContract(audioFormat: format)
        } catch {
            throw MeetingPCMSinkError.unsupportedClientFormat(error.localizedDescription)
        }
        try self.begin(relativeFilePath: relativeFilePath, format: format, contract: contract)
    }

    func begin(relativeFilePath: String, format: AVAudioFormat, contract: MeetingPCMFormatContract) throws {
        guard self.state == .idle else { throw MeetingPCMSinkError.alreadyBegun }
        let inputASBD = format.streamDescription.pointee
        let derivedContract: MeetingPCMFormatContract
        do {
            derivedContract = try MeetingPCMFormatContract(audioFormat: format)
        } catch {
            throw MeetingPCMSinkError.unsupportedClientFormat(error.localizedDescription)
        }
        guard derivedContract == contract else {
            throw MeetingPCMSinkError.formatMismatch(expected: contract.description, actual: derivedContract.description)
        }
        guard let monoInput = AVAudioFormat(
                  commonFormat: .pcmFormatFloat32,
                  sampleRate: inputASBD.mSampleRate,
                  channels: 1,
                  interleaved: false
              ),
              let targetOutput = AVAudioFormat(
                  commonFormat: .pcmFormatFloat32,
                  sampleRate: Self.targetSampleRate,
                  channels: AVAudioChannelCount(Self.targetChannelCount),
                  interleaved: false
              )
        else {
            throw MeetingPCMSinkError.unsupportedClientFormat("could not construct 16 kHz mono audio format")
        }

        let resampler: AVAudioConverter?
        if inputASBD.mSampleRate != Self.targetSampleRate {
            guard let built = AVAudioConverter(from: monoInput, to: targetOutput) else {
                throw MeetingPCMSinkError.unsupportedClientFormat("could not create resampler from \(inputASBD.mSampleRate) Hz to 16 kHz")
            }
            built.sampleRateConverterQuality = AVAudioQuality.high.rawValue
            resampler = built
        } else {
            resampler = nil
        }

        let paths = try self.resolvePaths(relativeFilePath)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatAppleLossless,
            AVSampleRateKey: Self.targetSampleRate,
            AVNumberOfChannelsKey: Self.targetChannelCount,
            AVEncoderBitDepthHintKey: 16,
        ]
        let file: AVAudioFile
        do {
            file = try AVAudioFile(
                forWriting: paths.partial,
                settings: settings,
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            )
        } catch {
            try? FileManager.default.removeItem(at: paths.partial)
            throw MeetingPCMSinkError.underlyingFileError("could not create ALAC CAF: \(error.localizedDescription)")
        }
        guard chmod(paths.partial.path, mode_t(0o600)) == 0 else {
            try? FileManager.default.removeItem(at: paths.partial)
            throw MeetingPCMSinkError.underlyingFileError("could not set partial permissions")
        }

        self.audioFile = file
        self.paths = paths
        self.inputContract = contract
        self.inputRate = inputASBD.mSampleRate
        self.inputChannels = inputASBD.mChannelsPerFrame
        self.monoInputFormat = monoInput
        self.outputFormat = targetOutput
        self.converter = resampler
        self.writtenOutputFrames = 0
        self.poisoned = false
        self.state = .open
    }

    func append(_ sampleBuffer: CMSampleBuffer) throws -> MeetingPCMAppendReceipt {
        guard self.state == .open,
              let file = self.audioFile,
              let expectedContract = self.inputContract,
              let monoInputFormat = self.monoInputFormat,
              let outputFormat = self.outputFormat
        else {
            if self.state == .idle { throw MeetingPCMSinkError.notBegun }
            throw MeetingPCMSinkError.alreadyFinalizedOrCancelled
        }
        guard !self.poisoned else { throw MeetingPCMSinkError.finalizationVerificationFailed("sink is poisoned") }
        guard CMSampleBufferIsValid(sampleBuffer), CMSampleBufferDataIsReady(sampleBuffer) else {
            throw MeetingPCMSinkError.invalidSampleBuffer("invalid or unready sample buffer")
        }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard pts.isValid, pts.isNumeric, !pts.isIndefinite, pts.timescale > 0 else {
            throw MeetingPCMSinkError.invalidPresentationTime
        }
        guard let desc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let incoming = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee
        else {
            throw MeetingPCMSinkError.invalidSampleBuffer("missing audio format description")
        }
        let incomingContract: MeetingPCMFormatContract
        do {
            incomingContract = try MeetingPCMFormatContract(formatDescription: desc)
        } catch {
            self.poisonAndClose()
            throw MeetingPCMSinkError.unsupportedClientFormat(error.localizedDescription)
        }
        guard incomingContract == expectedContract,
              incoming.mSampleRate == self.inputRate,
              incoming.mChannelsPerFrame == self.inputChannels,
              incoming.mBitsPerChannel == 32,
              (incoming.mFormatFlags & kAudioFormatFlagIsFloat) != 0,
              (incoming.mFormatFlags & kAudioFormatFlagIsSignedInteger) == 0
        else {
            self.poisonAndClose()
            throw MeetingPCMSinkError.formatMismatch(expected: expectedContract.description, actual: incomingContract.description)
        }

        let inputFrames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard inputFrames > 0 else { throw MeetingPCMSinkError.invalidSampleBuffer("zero frames") }

        let monoBuffer = try Self.extractMonoBuffer(
            sampleBuffer: sampleBuffer,
            frames: inputFrames,
            channels: Int(self.inputChannels),
            inputASBD: incoming,
            monoFormat: monoInputFormat
        )

        let bufferToWrite: AVAudioPCMBuffer
        if let converter = self.converter {
            let ratio = Self.targetSampleRate / self.inputRate
            let estimatedFrames = AVAudioFrameCount(max(1, Int(ceil(Double(inputFrames) * ratio)) + 64))
            guard let converted = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: estimatedFrames) else {
                self.poisonAndClose()
                throw MeetingPCMSinkError.underlyingFileError("could not allocate resample buffer")
            }
            var provided = false
            var conversionError: NSError?
            let status = converter.convert(to: converted, error: &conversionError) { _, outStatus in
                if provided {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                provided = true
                outStatus.pointee = .haveData
                return monoBuffer
            }
            if status == .error {
                self.poisonAndClose()
                throw MeetingPCMSinkError.underlyingFileError(
                    "audio resample failed: \(conversionError?.localizedDescription ?? "unknown")"
                )
            }
            bufferToWrite = converted
        } else {
            bufferToWrite = monoBuffer
        }

        let outFrames = Int64(bufferToWrite.frameLength)
        if outFrames > 0 {
            do {
                try file.write(from: bufferToWrite)
            } catch {
                self.poisonAndClose()
                throw MeetingPCMSinkError.underlyingFileError("ALAC write failed: \(error.localizedDescription)")
            }
            self.writtenOutputFrames += outFrames
        }

        let duration = CMTime(seconds: Double(inputFrames) / self.inputRate, preferredTimescale: 1_000_000_000)
        return MeetingPCMAppendReceipt(
            framesAccepted: Int64(inputFrames),
            framesWritten: outFrames,
            presentationStart: pts,
            presentationDuration: duration
        )
    }

    func finalize() -> Result<MeetingPCMFinalization, MeetingPCMSinkError> {
        guard self.state == .open, let paths = self.paths else {
            return .failure(self.state == .idle ? .notBegun : .alreadyFinalizedOrCancelled)
        }
        guard !self.poisoned else {
            self.removePartialAndClose()
            return .failure(.finalizationVerificationFailed("sink is poisoned"))
        }

        // Flush any buffered frames remaining in the resampler filter tail.
        if let converter = self.converter, let outputFormat = self.outputFormat, let file = self.audioFile {
            guard let tail = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: 4096) else {
                self.removePartialAndClose()
                self.state = .cancelled
                return .failure(.underlyingFileError("could not allocate resample flush buffer"))
            }
            while true {
                tail.frameLength = 0
                var conversionError: NSError?
                let status = converter.convert(to: tail, error: &conversionError) { _, outStatus in
                    outStatus.pointee = .endOfStream
                    return nil
                }
                if status == .error {
                    self.removePartialAndClose()
                    self.state = .cancelled
                    return .failure(.underlyingFileError(
                        "audio resample flush failed: \(conversionError?.localizedDescription ?? "unknown")"
                    ))
                }
                if tail.frameLength > 0 {
                    do {
                        try file.write(from: tail)
                    } catch {
                        self.removePartialAndClose()
                        self.state = .cancelled
                        return .failure(.underlyingFileError("ALAC flush write failed: \(error.localizedDescription)"))
                    }
                    self.writtenOutputFrames += Int64(tail.frameLength)
                }
                if status == .endOfStream || tail.frameLength == 0 {
                    break
                }
            }
        }

        guard self.writtenOutputFrames > 0 else {
            self.removePartialAndClose()
            self.state = .cancelled
            return .failure(.finalizationVerificationFailed("CAF contains no written frames"))
        }

        // Closing AVAudioFile flushes the ALAC frame table and finalizes the CAF header.
        self.audioFile = nil
        self.converter = nil

        do {
            let check = try Self.verify(paths.partial, expectedFrameCount: self.writtenOutputFrames)
            let identity = try Self.identity(paths.partial)
            guard !FileManager.default.fileExists(atPath: paths.final.path) else {
                throw MeetingPCMSinkError.finalPathAlreadyExists(paths.final.path)
            }
            try Self.fullSync(paths.partial)
            let beforePublish = try Self.identity(paths.partial)
            guard beforePublish.dev == identity.dev,
                  beforePublish.ino == identity.ino,
                  beforePublish.size == identity.size
            else {
                throw MeetingPCMSinkError.finalizationVerificationFailed("staged file changed before publication")
            }
            guard renameatx_np(AT_FDCWD, paths.partial.path, AT_FDCWD, paths.final.path, UInt32(RENAME_EXCL)) == 0 else {
                if errno == EEXIST { throw MeetingPCMSinkError.finalPathAlreadyExists(paths.final.path) }
                throw MeetingPCMSinkError.underlyingFileError("atomic rename failed: errno \(errno)")
            }
            try Self.syncDirectory(paths.final.deletingLastPathComponent())
            self.state = .finalized
            return try .success(MeetingPCMFinalization(
                relativeFilePath: self.relativePath(paths.final),
                byteCount: check.bytes,
                sha256: check.hash,
                sampleRate: check.rate,
                channelCount: check.channels,
                frameCount: check.frames
            ))
        } catch let error as MeetingPCMSinkError {
            self.state = .cancelled
            try? FileManager.default.removeItem(at: paths.partial)
            return .failure(error)
        } catch {
            self.state = .cancelled
            try? FileManager.default.removeItem(at: paths.partial)
            return .failure(.underlyingFileError(error.localizedDescription))
        }
    }

    func cancel() {
        guard self.state == .open || self.state == .idle else { return }
        self.removePartialAndClose()
        self.state = .cancelled
    }

    // MARK: - Helpers

    private func poisonAndClose() {
        self.poisoned = true
        self.audioFile = nil
        self.converter = nil
    }

    private func removePartialAndClose() {
        self.audioFile = nil
        self.converter = nil
        if let partial = self.paths?.partial {
            try? FileManager.default.removeItem(at: partial)
        }
    }

    private static func extractMonoBuffer(
        sampleBuffer: CMSampleBuffer,
        frames: Int,
        channels: Int,
        inputASBD: AudioStreamBasicDescription,
        monoFormat: AVAudioFormat
    ) throws -> AVAudioPCMBuffer {
        var requiredSize = 0
        let sizeStatus = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &requiredSize,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: nil
        )
        guard sizeStatus == noErr, requiredSize > 0 else {
            throw MeetingPCMSinkError.invalidSampleBuffer("cannot inspect audio buffer list")
        }

        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: requiredSize,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }
        let listPtr = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        var retained: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: listPtr,
            bufferListSize: requiredSize,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: UInt32(kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment),
            blockBufferOut: &retained
        )
        guard status == noErr else {
            throw MeetingPCMSinkError.invalidSampleBuffer("cannot access audio buffer list")
        }

        guard let monoBuffer = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: AVAudioFrameCount(frames)),
              let dst = monoBuffer.floatChannelData?[0]
        else {
            throw MeetingPCMSinkError.underlyingFileError("cannot allocate mono buffer")
        }
        monoBuffer.frameLength = AVAudioFrameCount(frames)

        let buffers = UnsafeMutableAudioBufferListPointer(listPtr)
        let isNonInterleaved = (inputASBD.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        let invChannels = 1.0 / Float(max(1, channels))

        if isNonInterleaved {
            guard buffers.count >= channels else {
                throw MeetingPCMSinkError.invalidSampleBuffer("planar buffer count mismatch")
            }
            var channelPtrs: [UnsafePointer<Float>] = []
            channelPtrs.reserveCapacity(channels)
            for ch in 0..<channels {
                guard let mData = buffers[ch].mData,
                      Int(buffers[ch].mDataByteSize) >= frames * MemoryLayout<Float>.size
                else {
                    throw MeetingPCMSinkError.invalidSampleBuffer("short planar channel buffer")
                }
                channelPtrs.append(UnsafePointer(mData.assumingMemoryBound(to: Float.self)))
            }
            if channels == 1 {
                let src = channelPtrs[0]
                for i in 0..<frames {
                    let s = src[i]
                    guard s.isFinite else { throw MeetingPCMSinkError.nonFiniteSample }
                    dst[i] = max(-1.0, min(1.0, s))
                }
            } else {
                for i in 0..<frames {
                    var sum: Float = 0
                    for ch in 0..<channels {
                        let s = channelPtrs[ch][i]
                        guard s.isFinite else { throw MeetingPCMSinkError.nonFiniteSample }
                        sum += s
                    }
                    dst[i] = max(-1.0, min(1.0, sum * invChannels))
                }
            }
        } else {
            guard let first = buffers.first,
                  let mData = first.mData,
                  Int(first.mDataByteSize) >= frames * channels * MemoryLayout<Float>.size
            else {
                throw MeetingPCMSinkError.invalidSampleBuffer("short interleaved buffer")
            }
            let src = mData.assumingMemoryBound(to: Float.self)
            if channels == 1 {
                for i in 0..<frames {
                    let s = src[i]
                    guard s.isFinite else { throw MeetingPCMSinkError.nonFiniteSample }
                    dst[i] = max(-1.0, min(1.0, s))
                }
            } else {
                for i in 0..<frames {
                    let base = i * channels
                    var sum: Float = 0
                    for ch in 0..<channels {
                        let s = src[base + ch]
                        guard s.isFinite else { throw MeetingPCMSinkError.nonFiniteSample }
                        sum += s
                    }
                    dst[i] = max(-1.0, min(1.0, sum * invChannels))
                }
            }
        }

        return monoBuffer
    }

    private func resolvePaths(_ relative: String) throws -> Paths {
        guard !relative.isEmpty, !relative.hasPrefix("/"), !relative.contains("\\"), relative.hasSuffix(".caf") else {
            throw MeetingPCMSinkError.invalidRelativePath(relative)
        }
        let components = relative.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard let filename = components.last,
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              !filename.contains(".partial.")
        else {
            throw MeetingPCMSinkError.invalidRelativePath(relative)
        }
        try Self.rejectSymlink(self.sessionDirectory)
        var parent = self.sessionDirectory
        for component in components.dropLast() {
            parent.appendPathComponent(component, isDirectory: true)
            if FileManager.default.fileExists(atPath: parent.path) {
                try Self.rejectSymlink(parent)
            } else {
                try FileManager.default.createDirectory(
                    at: parent,
                    withIntermediateDirectories: false,
                    attributes: [.posixPermissions: NSNumber(value: Int16(0o700))]
                )
            }
            guard chmod(parent.path, mode_t(0o700)) == 0 else {
                throw MeetingPCMSinkError.underlyingFileError("could not set directory permissions: \(parent.path)")
            }
        }
        let final = parent.appendingPathComponent(filename)
        if FileManager.default.fileExists(atPath: final.path) {
            try Self.rejectSymlink(final)
            throw MeetingPCMSinkError.finalPathAlreadyExists(relative)
        }
        let partial = parent.appendingPathComponent(String(filename.dropLast(4)) + ".\(UUID().uuidString).partial.caf")
        if FileManager.default.fileExists(atPath: partial.path) {
            throw MeetingPCMSinkError.partialPathAlreadyExists(partial.path)
        }
        return Paths(final: final, partial: partial)
    }

    private static func rejectSymlink(_ url: URL) throws {
        var st = stat()
        guard lstat(url.path, &st) == 0 else {
            if errno == ENOENT { return }
            throw MeetingPCMSinkError.underlyingFileError("cannot inspect \(url.path)")
        }
        if (st.st_mode & S_IFMT) == S_IFLNK {
            throw MeetingPCMSinkError.symlinkComponentRejected(url.path)
        }
    }

    private struct VerifiedALACAsset {
        let bytes: Int64
        let hash: String
        let rate: Double
        let channels: Int
        let frames: Int64
    }

    private static func verify(_ url: URL, expectedFrameCount: Int64) throws -> VerifiedALACAsset {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        guard format.sampleRate == Self.targetSampleRate,
              Int(format.channelCount) == Self.targetChannelCount,
              file.length > 0,
              Int64(file.length) == expectedFrameCount
        else {
            throw MeetingPCMSinkError.finalizationVerificationFailed(
                "ALAC CAF header or frame count mismatch (expected \(expectedFrameCount), got \(file.length))"
            )
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let bytes = (attrs[.size] as? NSNumber)?.int64Value, bytes > 0 else {
            throw MeetingPCMSinkError.finalizationVerificationFailed("ALAC CAF has zero bytes")
        }
        guard let hash = MeetingChunkPathConfinement.sha256Hex(contentsOf: url) else {
            throw MeetingPCMSinkError.finalizationVerificationFailed("could not hash ALAC CAF")
        }
        return VerifiedALACAsset(bytes: bytes, hash: hash, rate: format.sampleRate, channels: Int(format.channelCount), frames: Int64(file.length))
    }

    private static func identity(_ url: URL) throws -> Identity {
        var st = stat()
        guard lstat(url.path, &st) == 0 else {
            throw MeetingPCMSinkError.underlyingFileError("cannot stat \(url.path)")
        }
        return Identity(dev: st.st_dev, ino: st.st_ino, size: st.st_size)
    }

    private static func fullSync(_ url: URL) throws {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw MeetingPCMSinkError.underlyingFileError("cannot open for sync") }
        defer { close(fd) }
        if fcntl(fd, F_FULLFSYNC) != 0, fsync(fd) != 0 {
            throw MeetingPCMSinkError.underlyingFileError("fsync failed")
        }
    }

    private static func syncDirectory(_ url: URL) throws {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { return }
        defer { close(fd) }
        _ = fcntl(fd, F_FULLFSYNC)
    }

    private func relativePath(_ url: URL) throws -> String {
        let root = self.sessionDirectory.path.hasSuffix("/") ? self.sessionDirectory.path : self.sessionDirectory.path + "/"
        guard url.path.hasPrefix(root) else { throw MeetingPCMSinkError.invalidRelativePath(url.path) }
        return String(url.path.dropFirst(root.count))
    }
}
