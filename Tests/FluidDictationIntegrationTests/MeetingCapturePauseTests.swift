import AVFoundation
import CoreMedia
@testable import FluidVoice_Debug
import XCTest

final class MeetingCapturePauseTests: XCTestCase {
    private static let sampleRate: Int32 = 48_000
    private static let framesPerSample = 4800

    func testPausedAudioIsSavedAsSilenceWithoutBreakingTheTimeline() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("meeting-pause-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let gate = MeetingCapturePauseGate()
        let writer = try MeetingAudioChunkWriter(
            track: Self.track(), sessionDirectory: directory, chunkDuration: 60, eventHandler: { _ in }, pauseGate: gate
        )

        // One sample is 0.1 s. Index 2 is delivered while paused, index 3 only after resume.
        try writer.enqueue(Self.sample(0))
        try writer.enqueue(Self.sample(1))
        _ = await writer.snapshot()
        gate.setPaused(true, at: Self.time(2))
        try writer.enqueue(Self.sample(2))
        let pausedTrack = await writer.snapshot()
        gate.setPaused(false, at: Self.time(4))
        try writer.enqueue(Self.sample(3))
        try writer.enqueue(Self.sample(4))
        let track = await writer.stop()

        XCTAssertEqual(pausedTrack.health.status, .healthy)
        XCTAssertEqual(pausedTrack.health.silentForSeconds, 0, "a pause must not count towards the silent-meeting warning")
        XCTAssertEqual(track.chunks.count, 1)
        let chunk = try XCTUnwrap(track.chunks.first)
        XCTAssertTrue(chunk.discontinuities.isEmpty)

        let audio = try AVAudioFile(forReading: chunk.fileURL(relativeTo: directory))
        XCTAssertEqual(Int(audio.length), 5 * Self.framesPerSample)
        var frames: [Float] = []
        while audio.framePosition < audio.length {
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 4096))
            try audio.read(into: buffer)
            let channel = try XCTUnwrap(buffer.floatChannelData?[0])
            frames.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        }
        let peaks = stride(from: 0, to: frames.count, by: Self.framesPerSample).map { start in
            frames[start..<min(start + Self.framesPerSample, frames.count)].map(abs).max() ?? 0
        }
        XCTAssertEqual(peaks, [0.5, 0.5, 0, 0, 0.5])
    }

    func testSilencedSampleKeepsItsShapeAndLeavesTheSourceUntouched() throws {
        let gate = MeetingCapturePauseGate()
        let source = try Self.sample(3)
        gate.setPaused(true, at: Self.time(0))
        let silenced = try XCTUnwrap(gate.silencingPaused(source))

        XCTAssertEqual(try Self.peak(silenced), 0)
        XCTAssertEqual(try Self.peak(source), 0.5)
        XCTAssertEqual(CMSampleBufferGetPresentationTimeStamp(silenced), CMSampleBufferGetPresentationTimeStamp(source))
        XCTAssertEqual(CMSampleBufferGetDuration(silenced), CMSampleBufferGetDuration(source))
        XCTAssertEqual(CMSampleBufferGetNumSamples(silenced), CMSampleBufferGetNumSamples(source))
    }

    func testPlanarStereoIsSilencedOnBothChannels() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: Double(Self.sampleRate), channels: 2))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480))
        buffer.frameLength = 480
        for channel in 0..<2 {
            buffer.floatChannelData?[channel].update(repeating: 0.5, count: 480)
        }
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: Self.sampleRate), presentationTimeStamp: .zero, decodeTimeStamp: .invalid
        )
        var sample: CMSampleBuffer?
        XCTAssertEqual(CMSampleBufferCreate(
            allocator: nil,
            dataBuffer: nil,
            dataReady: false,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: format.formatDescription,
            sampleCount: 480,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &sample
        ), noErr)
        let source = try XCTUnwrap(sample)
        XCTAssertEqual(CMSampleBufferSetDataBufferFromAudioBufferList(
            source, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: buffer.audioBufferList
        ), noErr)

        let gate = MeetingCapturePauseGate()
        gate.setPaused(true)
        let silenced = try XCTUnwrap(MeetingLiveSampleCopy.copy(XCTUnwrap(gate.silencingPaused(source))))
        XCTAssertEqual(silenced.buffer.format.channelCount, 2)
        XCTAssertEqual(silenced.buffer.frameLength, 480)
        for channel in 0..<2 {
            let data = try XCTUnwrap(silenced.buffer.floatChannelData?[channel])
            XCTAssertTrue((0..<480).allSatisfy { data[$0] == 0 })
        }
    }

    func testResetForgetsAnUnfinishedPause() throws {
        let gate = MeetingCapturePauseGate()
        gate.setPaused(true, at: Self.time(0))
        gate.reset()
        XCTAssertFalse(try gate.excludes(Self.sample(1)))
    }

    private static func time(_ index: Int) -> CMTime {
        CMTime(value: Int64(self.sampleRate) + Int64(index * self.framesPerSample), timescale: self.sampleRate)
    }

    private static func sample(_ index: Int) throws -> CMSampleBuffer {
        try XCTUnwrap(MeetingAECPCMAdapter.synthesize(
            samples: [Float](repeating: 0.5, count: self.framesPerSample), presentationTime: self.time(index)
        ))
    }

    private static func peak(_ sample: CMSampleBuffer) throws -> Float {
        let copy = try XCTUnwrap(MeetingLiveSampleCopy.copy(sample))
        let data = try XCTUnwrap(copy.buffer.floatChannelData?[0])
        return (0..<Int(copy.buffer.frameLength)).map { abs(data[$0]) }.max() ?? 0
    }

    private static func track() -> MeetingAudioTrack {
        MeetingAudioTrack(
            id: UUID(),
            kind: .microphone,
            sourceIdentifier: "mic",
            sourceDisplayName: "Mic",
            format: nil,
            timebase: MeetingTimebaseMetadata(
                startedHostTime: 0, machTimebaseNumerator: 1, machTimebaseDenominator: 1, firstPresentationTime: nil
            ),
            health: .waiting,
            chunks: []
        )
    }
}
