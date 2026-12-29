@testable import FluidVoice_Debug
import TranscribeCpp
import XCTest

final class WhisperLanguageSelectionTests: XCTestCase {
    func testHungarianLanguageCodeIsAvailable() {
        XCTAssertEqual(VoiceEngineLanguageCatalog.whisperLanguageCode(for: "hu"), "hu")
        XCTAssertEqual(VoiceEngineLanguageCatalog.whisperLanguage(forCode: "hu")?.displayName, "Hungarian")
    }

    func testHebrewUsesWhisperLanguageCode() {
        XCTAssertEqual(VoiceEngineLanguageCatalog.whisperLanguageCode(for: "he"), "he")
        XCTAssertEqual(VoiceEngineLanguageCatalog.whisperLanguage(forCode: "he")?.displayName, "Hebrew")
    }

    func testWhisperRunOptionsUseSelectedLanguage() {
        XCTAssertEqual(WhisperProvider.runOptions(languageCode: "hu").language, "hu")
    }

    func testWhisperRunOptionsAllowAutomaticDetection() {
        XCTAssertNil(WhisperProvider.runOptions(languageCode: nil).language)
    }

    func testWhisperRunOptionsKeepLanguageFallbackAndTimestamps() {
        let options = WhisperProvider.runOptions(languageCode: nil, whisperLanguageCode: "hu")
        XCTAssertEqual(options.language, "hu")
        XCTAssertEqual(options.timestamps, .segment)
        XCTAssertEqual(WhisperProvider.runOptions(languageCode: "en", whisperLanguageCode: "hu").language, "en")
    }

    func testQwenDetectsLanguageWithoutInheritingWhisperSelection() {
        let options = WhisperProvider.runOptions(languageCode: nil, model: .qwen3Asr17B, whisperLanguageCode: "he")
        XCTAssertNil(options.language)
        XCTAssertEqual(options.timestamps, .none)
    }

    func testQwenHonorsExplicitLanguageWithoutRequestingTimestamps() {
        let options = WhisperProvider.runOptions(languageCode: "en", model: .qwen3Asr17B, whisperLanguageCode: "hu")
        XCTAssertEqual(options.language, "en")
        XCTAssertEqual(options.timestamps, .none)
    }

    func testQwenUsesItsOwnGGUFAndDoesNotExposeWhisperControls() {
        let model = SettingsStore.SpeechModel.qwen3Asr17B
        XCTAssertEqual(model.whisperModelFile, "Qwen3-ASR-1.7B-Q8_0.gguf")
        XCTAssertNil(model.legacyWhisperModelFile)
        XCTAssertEqual(model.provider, .qwen)
        XCTAssertFalse(model.isWhisperModel)
        XCTAssertFalse(model.supportsStreaming)
        XCTAssertTrue(model.hasPerformanceRatings)
        XCTAssertEqual(SettingsStore.SpeechModel.availableModels.contains(model), CPUArchitecture.isAppleSilicon)
        XCTAssertFalse(SettingsStore.SpeechModel.availableModels.contains(.qwen3Asr))
    }

    func testQwenTranscribesFixtureFromExistingModelAndPreservesWhisperCache() async throws {
        guard let modelPath = ProcessInfo.processInfo.environment["FLUIDVOICE_QWEN_MODEL_PATH"] else {
            throw XCTSkip("Set FLUIDVOICE_QWEN_MODEL_PATH to an existing Qwen GGUF for the local inference check.")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let modelFile = try XCTUnwrap(SettingsStore.SpeechModel.qwen3Asr17B.whisperModelFile)
        try FileManager.default.linkItem(at: URL(fileURLWithPath: modelPath), to: directory.appendingPathComponent(modelFile))
        let legacyFile = directory.appendingPathComponent("ggml-tiny.bin")
        try Data("unrelated Whisper cache".utf8).write(to: legacyFile)
        let provider = WhisperProvider(modelDirectory: directory, modelOverride: .qwen3Asr17B)
        guard provider.modelsExistOnDisk() else {
            return XCTFail("This check must reuse the existing model without downloading.")
        }

        try await provider.prepare()
        let samples = try AudioFixtureLoader.load16kMonoFloatSamples(named: "dictation_fixture", ext: "wav")
        let result = try await provider.transcribe(samples)

        XCTAssertTrue(result.text.lowercased().contains("hello"), "Unexpected fixture transcription: \(result.text)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacyFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: modelPath))
        print("Qwen fixture transcription: \(result.text)")
    }

    func testStoredWhisperLanguageSelectionResolution() {
        XCTAssertNil(SettingsStore.whisperLanguageCode(fromStoredValue: nil))
        XCTAssertNil(SettingsStore.whisperLanguageCode(fromStoredValue: "auto"))
        XCTAssertEqual(SettingsStore.whisperLanguageCode(fromStoredValue: "hu"), "hu")
        XCTAssertNil(SettingsStore.whisperLanguageCode(fromStoredValue: "unsupported"))
    }

    func testAutomaticWhisperLanguageRoundTripsThroughBackupValue() {
        let backupValue = SettingsStore.whisperLanguageBackupValue(for: nil)

        XCTAssertEqual(backupValue, "auto")
        XCTAssertNil(SettingsStore.whisperLanguageCode(fromBackupValue: backupValue))
    }

    func testForcedWhisperLanguageRoundTripsThroughBackupValue() {
        let backupValue = SettingsStore.whisperLanguageBackupValue(for: "hu")

        XCTAssertEqual(backupValue, "hu")
        XCTAssertEqual(SettingsStore.whisperLanguageCode(fromBackupValue: backupValue), "hu")
    }

    func testWhisperLanguageCodesAreUnique() {
        let languageCodes = VoiceEngineLanguageCatalog.whisperLanguages.compactMap {
            VoiceEngineLanguageCatalog.whisperLanguageCode(for: $0.id)
        }
        XCTAssertEqual(languageCodes.count, Set(languageCodes).count)
    }

    func testQwenUsesThirtySecondFileWindowsAndWhisperKeepsTwentyMinutes() {
        XCTAssertEqual(WhisperProvider.maxFileChunkSeconds(for: .qwen3Asr17B), 30)
        XCTAssertEqual(WhisperProvider.maxFileChunkSeconds(for: .whisperTiny), 20 * 60)
        XCTAssertEqual(WhisperProvider.maxFileChunkSeconds(for: .whisperLargeTurbo), 20 * 60)
        XCTAssertEqual(
            WhisperProvider(modelOverride: .qwen3Asr17B).maxFileChunkSeconds,
            30
        )
        XCTAssertEqual(
            WhisperProvider(modelOverride: .whisperTiny).maxFileChunkSeconds,
            20 * 60
        )
    }

    func testSplitSamplesKeepsWindowsAtOrUnderTheLimitWithoutTinySilentTail() {
        let samples = Array(repeating: Float(0.25), count: 30 * 16_000 * 2 + 4000)
        let pieces = WhisperProvider.splitSamples(samples, maxSamples: 30 * 16_000)

        XCTAssertEqual(pieces.count, 3)
        XCTAssertEqual(pieces.map(\.count), [480_000, 468_000, 16_000])
        XCTAssertTrue(pieces.allSatisfy { $0.count >= 16_000 && $0.count <= 30 * 16_000 })
        XCTAssertEqual(pieces.flatMap { $0 }, samples)
    }

    func testSplitSamplesPrefersQuietPauseOverMidWordCut() {
        var samples = Array(repeating: Float(0.5), count: 50 * 16_000)
        let pauseCenter = 28 * 16_000
        for index in (pauseCenter - 2000)..<(pauseCenter + 2000) {
            samples[index] = 0
        }

        let pieces = WhisperProvider.splitSamples(samples, maxSamples: 30 * 16_000)

        XCTAssertEqual(pieces.count, 2)
        guard pieces.count == 2 else { return }
        XCTAssertTrue((pauseCenter - 2000...pauseCenter + 2000).contains(pieces[0].count))
        XCTAssertTrue(pieces.allSatisfy { $0.count <= 30 * 16_000 })
        XCTAssertEqual(pieces.flatMap { $0 }, samples)
    }

    func testSplitSamplesHandlesOneSampleOverLimitWithoutTinySliver() {
        let samples = Array(repeating: Float(0.25), count: 30 * 16_000 + 1)
        let pieces = WhisperProvider.splitSamples(samples, maxSamples: 30 * 16_000)

        XCTAssertEqual(pieces.count, 2)
        XCTAssertTrue(pieces.allSatisfy { $0.count >= 16_000 && $0.count <= 30 * 16_000 })
        XCTAssertEqual(pieces.flatMap { $0 }, samples)
    }

    func testTruncatedOutputIsRetriedAsShorterWindows() async throws {
        let samples = Array(repeating: Float(0.1), count: 80_000)
        var calls: [Int] = []

        let result = try await WhisperProvider.transcribeRecoveringTruncation(samples: samples) { window in
            calls.append(window.count)
            if window.count > 40_000 {
                throw TranscribeError.outputTruncated(message: "output truncated", partial: nil)
            }
            return ASRTranscriptionResult(text: "w\(window.count)", confidence: 1)
        }

        XCTAssertEqual(calls, [80_000, 40_000, 40_000])
        XCTAssertEqual(result.text, "w40000 w40000")
    }

    func testTruncatedOutputPrefersQuietSplitNearMidpoint() async throws {
        var samples = Array(repeating: Float(0.5), count: 80_000)
        let pauseCenter = 36_000
        for index in (pauseCenter - 2000)..<(pauseCenter + 2000) {
            samples[index] = 0
        }
        var calls: [Int] = []

        let result = try await WhisperProvider.transcribeRecoveringTruncation(samples: samples) { window in
            calls.append(window.count)
            if window.count > 50_000 {
                throw TranscribeError.outputTruncated(message: "output truncated", partial: nil)
            }
            return ASRTranscriptionResult(text: "w\(window.count)", confidence: 1)
        }

        XCTAssertEqual(calls.count, 3)
        guard calls.count == 3 else { return }
        XCTAssertEqual(calls[0], 80_000)
        XCTAssertTrue((pauseCenter - 1600...pauseCenter + 1600).contains(calls[1]))
        XCTAssertEqual(calls[1] + calls[2], 80_000)
        XCTAssertEqual(result.text, "w\(calls[1]) w\(calls[2])")
    }

    func testTruncatedOutputStopsAtSplitDepthLimit() async {
        let samples = Array(repeating: Float(0.1), count: 160_000)
        var calls: [Int] = []
        do {
            _ = try await WhisperProvider.transcribeRecoveringTruncation(
                samples: samples,
                maxSplitDepth: 1
            ) { window in
                calls.append(window.count)
                throw TranscribeError.outputTruncated(message: "output truncated", partial: nil)
            }
            XCTFail("Truncated output past the split depth limit should fail")
        } catch let error as TranscribeError {
            guard case .outputTruncated = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(calls.count, 2)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testShortTruncatedOutputWithoutPartialTextStillFails() async {
        let samples = Array(repeating: Float(0.1), count: 20_000)
        do {
            _ = try await WhisperProvider.transcribeRecoveringTruncation(samples: samples) { _ in
                throw TranscribeError.outputTruncated(message: "output truncated", partial: nil)
            }
            XCTFail("A short truncated window with no partial text should still fail")
        } catch let error as TranscribeError {
            guard case .outputTruncated = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testNonTruncationErrorIsNotRetried() async {
        let samples = Array(repeating: Float(0.1), count: 80_000)
        var calls: [Int] = []
        do {
            _ = try await WhisperProvider.transcribeRecoveringTruncation(samples: samples) { window in
                calls.append(window.count)
                throw TranscribeError.outOfMemory("oom")
            }
            XCTFail("Non-truncation errors must be rethrown")
        } catch let error as TranscribeError {
            guard case .outOfMemory = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(calls, [80_000])
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}
