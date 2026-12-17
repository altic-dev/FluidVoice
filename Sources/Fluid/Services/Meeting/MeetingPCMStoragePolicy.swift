import Foundation

/// Storage budget for compact lossless (16 kHz mono ALAC CAF) meeting capture.
///
/// Meeting capture downmixes and resamples tracks to 16 kHz mono 16-bit ALAC at write time
/// (~35–75 MB/hr for two tracks vs ~5.3 GB/hr raw multi-channel Float32). This policy budgets
/// conservatively using the uncompressed 16 kHz mono Int16 ceiling (32 KB/s per track) plus
/// compact analysis headroom.
nonisolated enum MeetingPCMStoragePolicy {
    static let sampleRate: Int64 = 16_000
    static let bytesPerSample: Int64 = 2 // 16-bit mono ceiling (ALAC compresses further)
    static let defaultMeetingDuration: TimeInterval = 60 * 60
    static let safetyMultiplier: Double = 1.25
    static let materializationHeadroomBytes: Int64 = 192 * 1024 * 1024
    static let stagingHeadroomBytes: Int64 = 128 * 1024 * 1024

    static func trackCount(for mode: MeetingCaptureMode) -> Int {
        mode.capturesComputerAudio ? 2 : 1
    }

    /// Worst-case uncompressed ceiling in bytes per second for the capture topology.
    /// Each track is stored as 16 kHz mono 16-bit ALAC (bounded above by 32 KB/s per track).
    static func pcmBytesPerSecond(trackCount: Int) -> Int64 {
        let clampedTracks = Int64(max(1, min(trackCount, 2)))
        return self.sampleRate * self.bytesPerSample * clampedTracks
    }

    static func estimatedPCMBytes(
        trackCount: Int,
        duration: TimeInterval = Self.defaultMeetingDuration
    ) -> Int64 {
        guard duration.isFinite, duration > 0 else { return 0 }
        let seconds = Int64(ceil(duration))
        return self.pcmBytesPerSecond(trackCount: trackCount) * seconds
    }

    /// Free-space floor required before starting a capture.  The safety multiplier covers file
    /// headers, short overruns, and timeline duplication; the two fixed reserves cover the
    /// canonical 16 kHz materialization and temporary processing/staging files.
    static func requiredFreeBytes(
        trackCount: Int,
        duration: TimeInterval = Self.defaultMeetingDuration
    ) -> Int64 {
        let pcm = Double(estimatedPCMBytes(trackCount: trackCount, duration: duration))
        let protectedPCM = Int64(ceil(pcm * self.safetyMultiplier))
        return protectedPCM + self.materializationHeadroomBytes + self.stagingHeadroomBytes
    }

    static func requiredFreeSpaceDescription(trackCount: Int) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: self.requiredFreeBytes(trackCount: trackCount))
    }
}
