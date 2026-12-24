import AVFoundation
import CoreMedia
@testable import FluidVoice_Debug
import Foundation
import XCTest

final class MeetingPCMStoragePolicyTests: XCTestCase {
    func testBudgetMatchesCompact16kMonoCaptureTopologyAndIncludesWorkingHeadroom() {
        XCTAssertEqual(MeetingPCMStoragePolicy.pcmBytesPerSecond(trackCount: 1), 32_000)
        XCTAssertEqual(MeetingPCMStoragePolicy.pcmBytesPerSecond(trackCount: 2), 64_000)
        XCTAssertEqual(MeetingPCMStoragePolicy.estimatedPCMBytes(trackCount: 2), 64_000 * 60 * 60)
        let required = MeetingPCMStoragePolicy.requiredFreeBytes(trackCount: 2)
        XCTAssertGreaterThan(required, MeetingPCMStoragePolicy.estimatedPCMBytes(trackCount: 2))
        XCTAssertLessThan(required, 1024 * 1024 * 1024, "compact 16 kHz capture should not require multi-GB headroom")
        XCTAssertEqual(MeetingPCMStoragePolicy.trackCount(for: .onlineCall), 2)
        XCTAssertEqual(MeetingPCMStoragePolicy.trackCount(for: .inRoom), 1)
    }

    func testDefaultRetentionPolicyIsAfterTranscription() {
        let key = "MeetingAudioRetentionPolicy"
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: key)
        defer {
            if let previous { defaults.set(previous, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        defaults.removeObject(forKey: key)
        XCTAssertEqual(SettingsStore.shared.meetingAudioRetentionPolicy, .afterTranscription)
    }

    func testCompactALACWriterDownsamplesMultiChannelHighRateAudioUnder100MBPerHour() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FluidVoice-CompactALAC-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let timebase = MeetingTimebaseMetadata(startedHostTime: 0, machTimebaseNumerator: 1, machTimebaseDenominator: 1, firstPresentationTime: nil)
        let micTrack = MeetingAudioTrack(
            id: UUID(),
            kind: .microphone,
            sourceIdentifier: "mic",
            sourceDisplayName: "3ch 96k Mic",
            format: nil,
            timebase: timebase,
            health: .waiting,
            chunks: []
        )
        let appTrack = MeetingAudioTrack(
            id: UUID(),
            kind: .applicationAudio,
            sourceIdentifier: "app",
            sourceDisplayName: "2ch 48k App",
            format: nil,
            timebase: timebase,
            health: .waiting,
            chunks: []
        )

        let micWriter = try MeetingAudioChunkWriter(
            track: micTrack,
            sessionDirectory: root,
            chunkDuration: 60,
            eventHandler: { _ in },
            storageEncoding: .alac16kMonoCAFV1
        )
        let appWriter = try MeetingAudioChunkWriter(
            track: appTrack,
            sessionDirectory: root,
            chunkDuration: 60,
            eventHandler: { _ in },
            storageEncoding: .alac16kMonoCAFV1
        )

        // Simulate 2 seconds of 3-ch 96 kHz mic audio + 2-ch 48 kHz app audio (speech + pause duty cycle).
        for step in 0..<20 {
            let active = step % 2 == 0
            let micBuf = try Self.makeSampleBuffer(
                sampleRate: 96_000,
                channels: 3,
                frames: 9600,
                pts: CMTime(value: CMTimeValue(step * 9600), timescale: 96_000),
                amplitude: active ? 0.25 : 0.0
            )
            let appBuf = try Self.makeSampleBuffer(
                sampleRate: 48_000,
                channels: 2,
                frames: 4800,
                pts: CMTime(value: CMTimeValue(step * 4800), timescale: 48_000),
                amplitude: active ? 0.0 : 0.25
            )
            XCTAssertTrue(micWriter.enqueue(micBuf))
            XCTAssertTrue(appWriter.enqueue(appBuf))
        }

        let finalizedMic = await micWriter.stop()
        let finalizedApp = await appWriter.stop()

        XCTAssertNil(finalizedMic.health.detail, "mic writer error: \(finalizedMic.health.detail ?? "")")
        XCTAssertNil(finalizedApp.health.detail, "app writer error: \(finalizedApp.health.detail ?? "")")
        let micChunk = try XCTUnwrap(finalizedMic.chunks.first)
        let appChunk = try XCTUnwrap(finalizedApp.chunks.first)
        XCTAssertEqual(micChunk.captureAnalysisAsset?.encoding, .alac16kMonoCAFV1)
        XCTAssertEqual(micChunk.captureAnalysisAsset?.sampleRate, 16_000)
        XCTAssertEqual(micChunk.captureAnalysisAsset?.channelCount, 1)
        XCTAssertEqual(appChunk.captureAnalysisAsset?.encoding, .alac16kMonoCAFV1)
        XCTAssertEqual(appChunk.captureAnalysisAsset?.sampleRate, 16_000)
        XCTAssertEqual(appChunk.captureAnalysisAsset?.channelCount, 1)

        // Verify chunk observer accepts the compact ALAC CAF cleanly with exact lossless facts.
        let observer = MeetingChunkAudioObserver(sessionDirectory: root)
        if case let .observed(obs) = observer.observe(chunk: micChunk, trackID: finalizedMic.id) {
            XCTAssertEqual(obs.decoded.sampleRate, 16_000)
            XCTAssertEqual(obs.decoded.channelCount, 1)
            XCTAssertTrue(obs.decoded.codecPriming.isKnown)
        } else {
            XCTFail("MeetingChunkAudioObserver should accept compact ALAC CAF chunk")
        }

        // Combined 2-second byte size extrapolated to 1 hour (x1800) must be well under 100 MB/hr.
        let combinedTwoSecondBytes = micChunk.byteCount + appChunk.byteCount
        let extrapolatedHourlyMB = Double(combinedTwoSecondBytes) * 1800.0 / (1024.0 * 1024.0)
        XCTAssertLessThan(extrapolatedHourlyMB, 100.0, "Active two-track recording should be <100 MB/hr (got \(extrapolatedHourlyMB) MB/hr)")
    }

    func testStartupExpiredAudioCheckIsReadOnlyAndDetectsExpiredAndLeftoverAudio() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FluidVoice-Sweep-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = MeetingSessionStore(rootDirectory: root)
        let microphone = MeetingMicrophoneIdentity(captureDeviceID: "mic", displayName: "Mic")
        let configuration = MeetingCaptureConfiguration(mode: .inRoom, title: "Weekly Sync", microphone: microphone)
        let timebase = MeetingTimebaseMetadata(startedHostTime: 0, machTimebaseNumerator: 1, machTimebaseDenominator: 1, firstPresentationTime: nil)
        let micTrackID = UUID()
        let startedAt = Date().addingTimeInterval(-120)
        var session = MeetingSession(configuration: configuration, startedAt: startedAt, timebase: timebase)
        try await store.create(session)
        let sessionDir = try await store.sessionDirectory(for: session.id)
        let trackFile = sessionDir.appendingPathComponent("tracks/microphone/000000.caf")
        try FileManager.default.createDirectory(at: trackFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0xaa, count: 4096).write(to: trackFile)
        session.state = .completed
        session.endedAt = Date().addingTimeInterval(-10)
        session.notes = "Important decisions here"
        session.transcriptSegments = [
            MeetingTranscriptSegment(
                id: UUID(),
                start: MeetingMediaTime(value: 0, timescale: 1),
                end: MeetingMediaTime(value: 2, timescale: 1),
                sourceTrackID: micTrackID,
                speakerID: nil,
                text: "Let's ship this today.",
                revision: 0,
                status: .final,
                overlap: .none,
                completeness: .complete
            ),
        ]
        session.audioTracks = [
            MeetingAudioTrack(
                id: micTrackID,
                kind: .microphone,
                sourceIdentifier: "mic",
                sourceDisplayName: "Mic",
                format: nil,
                timebase: timebase,
                health: MeetingTrackHealth(status: .stopped, lastPresentationTime: nil, lastSampleAt: nil, level: 0, droppedSampleCount: 0, detail: nil),
                chunks: [
                    MeetingAudioChunk(
                        id: UUID(),
                        sequence: 0,
                        relativeFilePath: "tracks/microphone/000000.caf",
                        presentationStart: MeetingMediaTime(value: 0, timescale: 1),
                        presentationEnd: MeetingMediaTime(value: 2, timescale: 1),
                        discontinuities: [],
                        sha256: "deadbeef",
                        byteCount: 4096,
                        finalizationState: .finalized
                    ),
                ]
            ),
        ]
        try await store.save(session)
        XCTAssertTrue(FileManager.default.fileExists(atPath: trackFile.path))

        // Under `.never`, nothing is expired.
        let hasUnderNever = await MeetingSessionCoordinator.hasExpiredAudioOnDisk(store: store, policy: .never)
        XCTAssertFalse(hasUnderNever)

        // Under `.afterTranscription`, startup check detects expired audio without mutating disk or manifest.
        let hasUnderAfterTranscription = await MeetingSessionCoordinator.hasExpiredAudioOnDisk(
            store: store,
            policy: .afterTranscription
        )
        XCTAssertTrue(hasUnderAfterTranscription)
        XCTAssertTrue(FileManager.default.fileExists(atPath: trackFile.path), "read-only startup check must not delete files directly")
        let loadedUnchanged = try await store.load(id: session.id)
        let unchanged = try XCTUnwrap(loadedUnchanged)
        XCTAssertNil(unchanged.retention.audioDeletedAt)
        XCTAssertEqual(unchanged.notes, "Important decisions here")
        XCTAssertEqual(unchanged.transcriptSegments.first?.text, "Let's ship this today.")

        // Once audioDeletedAt is set, leftover files still trigger sweep; removing them clears the check.
        session.retention.audioDeletedAt = Date()
        try await store.save(session)
        let hasLeftover = await MeetingSessionCoordinator.hasExpiredAudioOnDisk(store: store, policy: .never)
        XCTAssertTrue(hasLeftover)

        try await store.deleteAudioFiles(for: session.id)
        let hasAfterDelete = await MeetingSessionCoordinator.hasExpiredAudioOnDisk(store: store, policy: .afterTranscription)
        XCTAssertFalse(hasAfterDelete)
    }

    private static func makeSampleBuffer(
        sampleRate: Double,
        channels: Int,
        frames: Int,
        pts: CMTime,
        amplitude: Float
    ) throws -> CMSampleBuffer {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked,
            mBytesPerPacket: UInt32(channels * 4),
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(channels * 4),
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var formatDesc: CMAudioFormatDescription?
        guard CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &formatDesc
        ) == noErr, let formatDesc else {
            throw NSError(domain: "Test", code: 1)
        }
        let sampleCount = frames * channels
        var samples = [Float](repeating: 0, count: sampleCount)
        if amplitude > 0 {
            for f in 0..<frames {
                let v = sin(Float(f) * 0.05) * amplitude
                for c in 0..<channels { samples[f * channels + c] = v }
            }
        }
        let byteCount = sampleCount * MemoryLayout<Float>.size
        var blockBuffer: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: 0,
            blockBufferOut: &blockBuffer
        ) == noErr, let blockBuffer else {
            throw NSError(domain: "Test", code: 2)
        }
        samples.withUnsafeBytes { raw in
            guard let baseAddress = raw.baseAddress else { return }
            _ = CMBlockBufferReplaceDataBytes(with: baseAddress, blockBuffer: blockBuffer, offsetIntoDestination: 0, dataLength: byteCount)
        }
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(sampleRate)),
            presentationTimeStamp: pts,
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreate(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            dataReady: true,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: formatDesc,
            sampleCount: frames,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &sampleBuffer
        ) == noErr, let sampleBuffer else {
            throw NSError(domain: "Test", code: 3)
        }
        return sampleBuffer
    }

    func testFirstPlaybackURLUsesArchiveWhenReadyAndOtherwiseUsesFinalizedCAFPath() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FluidVoice-PCM-presentation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let pcmPath = "tracks/microphone/000000.caf"
        let archivePath = "archive/microphone/000000.m4a"
        let pcmURL = root.appendingPathComponent(pcmPath)
        try FileManager.default.createDirectory(at: pcmURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: pcmURL)

        let microphone = MeetingMicrophoneIdentity(captureDeviceID: "mic", displayName: "Mic")
        let configuration = MeetingCaptureConfiguration(mode: .inRoom, title: "PCM", microphone: microphone)
        let timebase = MeetingTimebaseMetadata(startedHostTime: 0, machTimebaseNumerator: 1, machTimebaseDenominator: 1, firstPresentationTime: nil)
        var session = MeetingSession(configuration: configuration, timebase: timebase)
        let chunk = MeetingAudioChunk(
            id: UUID(),
            sequence: 0,
            relativeFilePath: pcmPath,
            presentationStart: MeetingMediaTime(value: 0, timescale: 1),
            presentationEnd: MeetingMediaTime(value: 1, timescale: 1),
            discontinuities: [],
            sha256: "hash",
            byteCount: 1,
            finalizationState: .finalized,
            audioSchemaVersion: 2,
            captureAnalysisAsset: MeetingAudioAsset(
                role: .captureAnalysis,
                encoding: .linearPCMFloat32CAFV1,
                presence: .ready,
                relativeFilePath: pcmPath,
                byteCount: 1,
                sha256: "hash",
                sampleRate: 48_000,
                channelCount: 1,
                frameCount: 1
            )
        )
        session.audioTracks = [MeetingAudioTrack(
            id: UUID(),
            kind: .microphone,
            sourceIdentifier: "mic",
            sourceDisplayName: "Mic",
            format: nil,
            timebase: timebase,
            health: .waiting,
            chunks: [chunk]
        )]

        XCTAssertEqual(MeetingAudioPresentation.firstPlaybackURL(in: session, directory: root), pcmURL)

        var archivedChunk = chunk
        archivedChunk.playbackArchiveAsset = MeetingAudioAsset(
            role: .playbackArchive,
            encoding: .aacLCM4AV1,
            presence: .ready,
            relativeFilePath: archivePath,
            byteCount: 1,
            sha256: "archive",
            sampleRate: 48_000,
            channelCount: 1,
            frameCount: 1,
            sourceAssetSHA256: "hash"
        )
        session.audioTracks[0].chunks = [archivedChunk]
        let archiveURL = root.appendingPathComponent(archivePath)
        try FileManager.default.createDirectory(at: archiveURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([2]).write(to: archiveURL)
        XCTAssertEqual(MeetingAudioPresentation.firstPlaybackURL(in: session, directory: root), archiveURL)
    }
}
