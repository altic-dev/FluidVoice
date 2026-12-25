import CoreMedia
import Foundation

/// Replaces paused audio with silence of the same length. Keeping the samples flowing leaves the
/// meeting timeline, echo cancellation and capture watchdogs undisturbed by a pause.
final nonisolated class MeetingCapturePauseGate: @unchecked Sendable {
    private let lock = NSLock()
    private var pausedSince: CMTime?
    private var finishedPauses: [CMTimeRange] = []

    func setPaused(_ paused: Bool, at time: CMTime = CMClockGetTime(CMClockGetHostTimeClock())) {
        self.lock.withLock {
            if paused {
                self.pausedSince = self.pausedSince ?? time
            } else if let start = self.pausedSince {
                self.finishedPauses.append(CMTimeRange(start: start, end: time))
                self.pausedSince = nil
            }
        }
    }

    func reset() {
        self.lock.withLock {
            self.pausedSince = nil
            self.finishedPauses = []
        }
    }

    /// Queues and echo cancellation can deliver paused audio after resume, so finished pauses are
    /// matched by capture time. While paused, everything is excluded whatever clock it carries.
    func excludes(_ sampleBuffer: CMSampleBuffer) -> Bool {
        self.lock.withLock {
            if self.pausedSince != nil { return true }
            guard !self.finishedPauses.isEmpty else { return false }
            let start = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            guard start.isNumeric else { return false }
            let duration = CMSampleBufferGetDuration(sampleBuffer)
            let end = duration.isNumeric ? start + duration : start
            return self.finishedPauses.contains { start < $0.end && end > $0.start }
        }
    }

    /// Nil when paused audio could not be silenced; the caller must drop the sample.
    func silencingPaused(_ sampleBuffer: CMSampleBuffer) -> CMSampleBuffer? {
        self.excludes(sampleBuffer) ? Self.silentCopy(of: sampleBuffer) : sampleBuffer
    }

    static func silentCopy(of source: CMSampleBuffer) -> CMSampleBuffer? {
        guard let sourceData = CMSampleBufferGetDataBuffer(source),
              let formatDescription = CMSampleBufferGetFormatDescription(source)
        else { return nil }
        let length = CMBlockBufferGetDataLength(sourceData)
        var block: CMBlockBuffer?
        let blockStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: length,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: length,
            flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &block
        )
        guard blockStatus == noErr, let block,
              CMBlockBufferFillDataBytes(with: 0, blockBuffer: block, offsetIntoDestination: 0, dataLength: length) == noErr
        else { return nil }

        var copy: CMSampleBuffer?
        let status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: formatDescription,
            sampleCount: CMSampleBufferGetNumSamples(source),
            presentationTimeStamp: CMSampleBufferGetPresentationTimeStamp(source),
            packetDescriptions: nil,
            sampleBufferOut: &copy
        )
        return status == noErr ? copy : nil
    }
}
