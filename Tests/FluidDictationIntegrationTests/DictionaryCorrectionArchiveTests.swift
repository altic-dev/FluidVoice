import AVFoundation
@testable import FluidVoice_Debug
import Foundation
import XCTest

final class DictionaryCorrectionArchiveTests: XCTestCase {
    func testInsertionExtractionRoundTripPermissionsAndQuota() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("correction-archive-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date()
        let samples: [Float] = (0..<16_000).map { sin(Float($0) * 0.01) * 0.25 }
        let recording = try XCTUnwrap(
            DictionaryCorrectionRecording(model: "fixture", rawTranscript: "Send Nora the report.", samples: samples, now: now)
        )
        let before = "PRIVATE PREFIX 🐈 Send Nora the report. PRIVATE SUFFIX"
        let after = "PRIVATE PREFIX 🐈 Send Norah the report. PRIVATE SUFFIX"
        let range = (before as NSString).range(of: "Send Nora the report.")
        let id = UUID()
        let example = try XCTUnwrap(DictionaryCorrectionExample.make(
            id: id,
            recording: recording,
            before: before,
            after: after,
            insertedRange: range,
            heardWord: "Nora",
            correctedWord: "Norah",
            now: now
        ))
        XCTAssertEqual(example.originalText, "Send Nora the report.")
        XCTAssertEqual(example.correctedText, "Send Norah the report.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path), "Detection alone must not write anything")

        XCTAssertNil(DictionaryCorrectionExample.make(
            id: id,
            recording: recording,
            before: before,
            after: after.replacingOccurrences(of: "SUFFIX", with: "EDIT"),
            insertedRange: range,
            heardWord: "Nora",
            correctedWord: "Norah",
            now: now
        ))
        for invalid in [NSRange(location: NSNotFound, length: 1), NSRange(location: 0, length: Int.max), NSRange(location: 0, length: 0)] {
            XCTAssertNil(DictionaryCorrectionExample.make(
                id: id,
                recording: recording,
                before: before,
                after: after,
                insertedRange: invalid,
                heardWord: "Nora",
                correctedWord: "Norah",
                now: now
            ))
        }
        XCTAssertNil(DictionaryCorrectionExample.make(
            id: id,
            recording: recording,
            before: before,
            after: after,
            insertedRange: range,
            heardWord: "Nora",
            correctedWord: "Norah",
            now: now.addingTimeInterval(121)
        ))

        let archive = DictionaryCorrectionArchive(directory: root)
        try await archive.saveAccepted(example, now: now)
        let folder = root.appendingPathComponent(id.uuidString)
        let json = try Data(contentsOf: folder.appendingPathComponent("example.json"))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let metadata = try decoder.decode(DictionaryCorrectionArchive.Metadata.self, from: json)
        XCTAssertEqual(metadata.originalText, example.originalText)
        XCTAssertEqual(metadata.correctedText, example.correctedText)
        XCTAssertEqual(metadata.rawTranscript, recording.rawTranscript)
        XCTAssertEqual(metadata.recordingID, recording.id)
        XCTAssertEqual(String(data: json, encoding: .utf8)?.contains("PRIVATE"), false)

        let audio = try AVAudioFile(forReading: folder.appendingPathComponent("audio.wav"))
        XCTAssertEqual(audio.length, Int64(samples.count))
        XCTAssertEqual(audio.processingFormat.sampleRate, 16_000)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 4096))
        var decoded: [Float] = []
        while audio.framePosition < audio.length {
            try audio.read(into: buffer)
            XCTAssertGreaterThan(buffer.frameLength, 0)
            let channel = try XCTUnwrap(buffer.floatChannelData?[0])
            decoded.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        }
        XCTAssertEqual(decoded, samples)

        try await archive.saveAccepted(example)
        let entries = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertEqual(Set(entries), Set([id.uuidString, "README.txt"]))
        let permissions = try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("audio.wav").path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue, 0o600)

        let limited = DictionaryCorrectionArchive(directory: root, maximumBytes: 1)
        let other = DictionaryCorrectionExample(
            id: UUID(),
            recording: recording,
            originalText: example.originalText,
            correctedText: example.correctedText,
            heardWord: "Nora",
            correctedWord: "Norah"
        )
        do {
            try await limited.saveAccepted(other)
            XCTFail("Quota must reject")
        } catch DictionaryCorrectionArchive.ArchiveError.capacityReached {}
        let preserved = try Data(contentsOf: folder.appendingPathComponent("example.json"))
        XCTAssertEqual(preserved, json)

        let reopened = DictionaryCorrectionArchive(directory: root)
        try await reopened.saveAccepted(example)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("audio.wav").path))
    }
}
