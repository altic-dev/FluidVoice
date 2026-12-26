import Carbon.HIToolbox
import CoreGraphics
@testable import FluidVoice_Debug
import XCTest

@MainActor
final class SpokenSendTests: XCTestCase {
    func testShortCountdownWaitsForTheRemainingSilence() {
        XCTAssertEqual(SpokenSendParser.remainingSilence(since: 0.25, now: 0.5), 0.1, accuracy: 0.00_001)
        XCTAssertEqual(SpokenSendParser.remainingSilence(since: 0.25, now: 0.61), 0)
    }

    func testDisabledFeatureLeavesTextUntouched() {
        XCTAssertEqual(
            SpokenSendParser.parse("Hello send it", phrase: "send it", enabled: false),
            SpokenSendParseResult(text: "Hello send it", shouldSend: false)
        )
    }

    func testTerminalPhraseIsRemovedAndArmsSend() {
        XCTAssertEqual(
            SpokenSendParser.parse("Hello there, send it.", phrase: "send it", enabled: true),
            SpokenSendParseResult(text: "Hello there.", shouldSend: true)
        )
    }

    func testCapitalizationAndFullStopDoNotAffectSend() {
        XCTAssertEqual(
            SpokenSendParser.parse("Ready to go, SEND IT.", phrase: "send it", enabled: true),
            SpokenSendParseResult(text: "Ready to go.", shouldSend: true)
        )
    }

    func testNearbyTrailingPunctuationDoesNotAffectSend() {
        XCTAssertEqual(
            SpokenSendParser.parse(#"Ready to go — send it…")]"#, phrase: "send it", enabled: true),
            SpokenSendParseResult(text: "Ready to go.", shouldSend: true)
        )
    }

    func testPhraseInMiddleDoesNotArmSend() {
        XCTAssertEqual(
            SpokenSendParser.parse("Send it when you are ready", phrase: "send it", enabled: true),
            SpokenSendParseResult(text: "Send it when you are ready", shouldSend: false)
        )
    }

    func testTerminalPhraseDoesNotRequireLeadingOrTrailingPunctuation() {
        XCTAssertEqual(
            SpokenSendParser.parse("Ready to go send it", phrase: "send it", enabled: true),
            SpokenSendParseResult(text: "Ready to go.", shouldSend: true)
        )
    }

    func testRepeatedTerminalPhrasesAreAllRemoved() {
        XCTAssertEqual(
            SpokenSendParser.parse("I wanna send it, send it.", phrase: "send it", enabled: true),
            SpokenSendParseResult(text: "I wanna.", shouldSend: true)
        )
        XCTAssertEqual(
            SpokenSendParser.parse("Ready SEND IT send it", phrase: "send it", enabled: true),
            SpokenSendParseResult(text: "Ready.", shouldSend: true)
        )
        XCTAssertEqual(
            SpokenSendParser.parse("send it, send it.", phrase: "send it", enabled: true),
            SpokenSendParseResult(text: "", shouldSend: true)
        )
    }

    func testRepeatedTrailingSeparatorsCollapseToOneSentenceEnding() {
        XCTAssertEqual(
            SpokenSendParser.parse("Ready,,,,; — send it", phrase: "send it", enabled: true),
            SpokenSendParseResult(text: "Ready.", shouldSend: true)
        )
        XCTAssertEqual(
            SpokenSendParser.parse("Ready.,,,;— send it, send it.", phrase: "send it", enabled: true),
            SpokenSendParseResult(text: "Ready.", shouldSend: true)
        )
        XCTAssertEqual(
            SpokenSendParser.parse("Ready?,,, send it", phrase: "send it", enabled: true),
            SpokenSendParseResult(text: "Ready?", shouldSend: true)
        )
    }

    func testFinalQuestionOrExclamationMarkIsPreserved() {
        XCTAssertEqual(
            SpokenSendParser.parse("Are we ready? send it.", phrase: "send it", enabled: true),
            SpokenSendParseResult(text: "Are we ready?", shouldSend: true)
        )
        XCTAssertEqual(
            SpokenSendParser.parse("Ship it! send it.", phrase: "send it", enabled: true),
            SpokenSendParseResult(text: "Ship it!", shouldSend: true)
        )
    }

    func testImmediateStopFollowsSpokenSendSwitchOnly() {
        XCTAssertTrue(
            SpokenSendParser.shouldStopImmediately(
                "Ready, send it.",
                phrase: "send it",
                spokenSendEnabled: true
            )
        )
        XCTAssertFalse(
            SpokenSendParser.shouldStopImmediately(
                "Ready, send it.",
                phrase: "send it",
                spokenSendEnabled: false
            )
        )
    }

    func testEveryWaitLeavesRoomForTheSilenceCheck() {
        XCTAssertEqual(SettingsStore.SpokenSendWait.allCases.map(\.seconds), [0.5, 1.5, 3])
        for wait in SettingsStore.SpokenSendWait.allCases {
            // A shorter wait could never see enough quiet to send.
            XCTAssertGreaterThanOrEqual(wait.seconds, SpokenSendParser.immediateStopRequiredSilenceDuration, wait.displayName)
        }
    }

    func testImmediateStopDoesNotTriggerForPhraseInMiddle() {
        XCTAssertFalse(
            SpokenSendParser.shouldStopImmediately(
                "Send it when you are ready",
                phrase: "send it",
                spokenSendEnabled: true
            )
        )
    }

    func testTerminalASRRefinementStaysArmed() {
        XCTAssertTrue(
            SpokenSendParser.shouldStopImmediately(
                "Ready, send it",
                phrase: "send it",
                spokenSendEnabled: true
            )
        )
        XCTAssertTrue(
            SpokenSendParser.shouldStopImmediately(
                "Ready, SEND IT.",
                phrase: "send it",
                spokenSendEnabled: true
            )
        )
        XCTAssertFalse(
            SpokenSendParser.shouldStopImmediately(
                "Ready, send it after I finish this sentence.",
                phrase: "send it",
                spokenSendEnabled: true
            )
        )
    }

    func testArmedSendSurvivesNoisyStreamingRefinements() {
        let armed = "Ready to go, send it."
        for noisy in ["Ready to go, sent it.", "Ready to go, send", "Ready to go send it", "Ready to go —", ""] {
            XCTAssertTrue(
                SpokenSendParser.isArmed(noisy, armedText: armed, phrase: "send it", enabled: true),
                "\(noisy) must keep the send armed"
            )
        }
        XCTAssertFalse(
            SpokenSendParser.isArmed("Ready to go, send it to Bob", armedText: armed, phrase: "send it", enabled: true)
        )
        XCTAssertFalse(
            SpokenSendParser.isArmed("Ready to go, sent it.", armedText: nil, phrase: "send it", enabled: true)
        )
        XCTAssertFalse(
            SpokenSendParser.isArmed("Ready to go, send it.", armedText: armed, phrase: "send it", enabled: false)
        )
    }

    func testArmedCountdownCompletesThroughNoisyPartial() {
        XCTAssertTrue(
            SpokenSendParser.canCompleteImmediateStop(
                "Ready, sent it.",
                phrase: "send it",
                spokenSendEnabled: true,
                quietDuration: SpokenSendParser.immediateStopRequiredSilenceDuration,
                armedText: "Ready, send it."
            )
        )
        XCTAssertFalse(
            SpokenSendParser.canCompleteImmediateStop(
                "Ready, send it after I finish this sentence.",
                phrase: "send it",
                spokenSendEnabled: true,
                quietDuration: SpokenSendParser.immediateStopRequiredSilenceDuration,
                armedText: "Ready, send it."
            )
        )
    }

    func testArmedFinalParseAcceptsNearMissPhrase() {
        XCTAssertEqual(
            SpokenSendParser.parseArmed("Ready to go, sent it.", phrase: "send it", enabled: true, wasArmed: true),
            SpokenSendParseResult(text: "Ready to go.", shouldSend: true)
        )
        XCTAssertEqual(
            SpokenSendParser.parseArmed("Ready to go, Send It", phrase: "send it", enabled: true, wasArmed: false),
            SpokenSendParseResult(text: "Ready to go.", shouldSend: true)
        )
        XCTAssertEqual(
            SpokenSendParser.parseArmed("Ready to go, sent it.", phrase: "send it", enabled: true, wasArmed: false),
            SpokenSendParseResult(text: "Ready to go, sent it.", shouldSend: false)
        )
        XCTAssertEqual(
            SpokenSendParser.parseArmed("Ready to go, send it to Bob", phrase: "send it", enabled: true, wasArmed: true),
            SpokenSendParseResult(text: "Ready to go, send it to Bob", shouldSend: false)
        )
        XCTAssertEqual(
            SpokenSendParser.parseArmed("Please type literal send it.", phrase: "send it", enabled: true, wasArmed: true),
            SpokenSendParseResult(text: "Please type send it", shouldSend: false)
        )
    }

    // MARK: - Adversarial: arming state machine

    private func run(_ partials: [String], phrase: String = "send it", eligible: Bool = true) -> (results: [Bool], state: SpokenSendArmingState) {
        var state = SpokenSendArmingState()
        let results = partials.map { state.update(partial: $0, isEligible: eligible, phrase: phrase) }
        return (results, state)
    }

    func testArmingSurvivesRealisticNoisyStream() {
        let stream = ["Ready", "Ready send", "Ready send it", "Ready sent it.", "Ready send", "Ready, send it.", "Ready, SEND IT"]
        let (results, state) = self.run(stream)
        XCTAssertEqual(results, [false, false, true, true, true, true, true])
        XCTAssertTrue(state.wasArmed)
    }

    func testArmingDisarmsWhenSpeechContinues() {
        let (results, state) = self.run(["Ready send it", "Ready send it to", "Ready send it to Bob"])
        XCTAssertEqual(results, [true, false, false])
        XCTAssertFalse(state.wasArmed)
    }

    func testArmingReArmsAfterContinuation() {
        let (results, state) = self.run(["Ready send it", "Ready send it to Bob", "Ready send it to Bob send it"])
        XCTAssertEqual(results, [true, false, true])
        XCTAssertEqual(state.armedText, "Ready send it to Bob send it")
    }

    func testArmingIsKeptAcrossTheStopPartial() {
        var state = SpokenSendArmingState()
        XCTAssertTrue(state.update(partial: "Ready send it", isEligible: true, phrase: "send it"))
        XCTAssertFalse(state.update(partial: "", isEligible: false, phrase: "send it"))
        XCTAssertTrue(state.wasArmed, "an ineligible partial must not forget the armed send")
        state.reset()
        XCTAssertFalse(state.wasArmed)
    }

    func testArmingNeverStartsFromANearMiss() {
        let (results, state) = self.run(["Ready sent it", "Ready sent it.", "Ready send"])
        XCTAssertEqual(results, [false, false, false])
        XCTAssertFalse(state.wasArmed)
    }

    func testArmingIgnoresPhraseInTheMiddle() {
        let (results, _) = self.run(["send it now please", "send it now please thanks"])
        XCTAssertEqual(results, [false, false])
    }

    func testArmingHoldsThroughPunctuationOnlyRefinements() {
        let (results, _) = self.run(["Ready send it", "Ready — send it …", "Ready, send it. —"])
        XCTAssertEqual(results, [true, true, true])
    }

    func testArmingWithCustomPhraseContainingRegexCharacters() {
        let (results, state) = self.run(["Done. ship it (now)", "Done. ship it (now"], phrase: "ship it (now)")
        XCTAssertEqual(results, [true, true])
        XCTAssertTrue(state.wasArmed)
    }

    func testPunctuationOnlySendPhraseMatchesLiterallyAndBlankPhraseDoesNothing() {
        var state = SpokenSendArmingState()
        XCTAssertTrue(state.update(partial: "Hi !!!", isEligible: true, phrase: "!!!"))
        XCTAssertTrue(SpokenSendParser.parseArmed("Hi !!!", phrase: "!!!", enabled: true, wasArmed: true).shouldSend)
        XCTAssertEqual(
            SpokenSendParser.parseArmed("Hi", phrase: "   ", enabled: true, wasArmed: true),
            SpokenSendParseResult(text: "Hi", shouldSend: false)
        )
    }

    func testArmingStaysFastOnVeryLongPartials() {
        let long = Array(repeating: "word", count: 5000).joined(separator: " ") + " send it"
        var state = SpokenSendArmingState()
        let started = Date()
        for _ in 0..<20 {
            XCTAssertTrue(state.update(partial: long, isEligible: true, phrase: "send it"))
            XCTAssertTrue(state.update(partial: long + ".", isEligible: true, phrase: "send it"))
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.0)
    }

    // MARK: - Adversarial: near-miss final parse

    func testNearMissIsRefusedForVeryShortPhrases() {
        XCTAssertEqual(
            SpokenSendParser.parseArmed("The end", phrase: "send", enabled: true, wasArmed: true),
            SpokenSendParseResult(text: "The end", shouldSend: false)
        )
        XCTAssertEqual(
            SpokenSendParser.parseArmed("The send", phrase: "send", enabled: true, wasArmed: true),
            SpokenSendParseResult(text: "The.", shouldSend: true)
        )
    }

    func testNearMissAllowsOneEditForTwoWordPhrase() {
        for tail in ["sent it", "sand it", "send if", "sendit", "Send It"] {
            XCTAssertEqual(
                SpokenSendParser.parseArmed("Ready \(tail)", phrase: "send it", enabled: true, wasArmed: true),
                SpokenSendParseResult(text: "Ready.", shouldSend: true),
                tail
            )
        }
        for tail in ["sending", "send", "sent him", "end it", "spend a bit", "bend it", "tend it"] {
            XCTAssertFalse(
                SpokenSendParser.parseArmed("Ready \(tail)", phrase: "send it", enabled: true, wasArmed: true).shouldSend,
                tail
            )
        }
    }

    func testNearMissRequiresPhraseAtTheVeryEnd() {
        XCTAssertFalse(
            SpokenSendParser.parseArmed("Ready sent it now", phrase: "send it", enabled: true, wasArmed: true).shouldSend
        )
    }

    func testNearMissIsIgnoredWhenDisabledOrNotArmed() {
        XCTAssertFalse(SpokenSendParser.parseArmed("Ready sent it", phrase: "send it", enabled: false, wasArmed: true).shouldSend)
        XCTAssertFalse(SpokenSendParser.parseArmed("Ready sent it", phrase: "send it", enabled: true, wasArmed: false).shouldSend)
    }

    func testNearMissOnEmptyOrShortTextIsSafe() {
        XCTAssertEqual(
            SpokenSendParser.parseArmed("", phrase: "send it", enabled: true, wasArmed: true),
            SpokenSendParseResult(text: "", shouldSend: false)
        )
        XCTAssertEqual(
            SpokenSendParser.parseArmed("it", phrase: "send it", enabled: true, wasArmed: true),
            SpokenSendParseResult(text: "it", shouldSend: false)
        )
    }

    // MARK: - Adversarial: paste key sequence

    func testPasteSequenceUsesSessionVEventsWithLeftCommandFlags() throws {
        let events = SystemPasteCommandPoster.makePasteEvents()
        XCTAssertEqual(SystemPasteCommandPoster.pasteEventTapLocation, .cgSessionEventTap)
        XCTAssertEqual(events.count, 2)
        let keyCodes = events.map { CGKeyCode($0.getIntegerValueField(.keyboardEventKeycode)) }
        XCTAssertEqual(keyCodes, [
            TypingService.pasteVirtualKeyCode, TypingService.pasteVirtualKeyCode,
        ])
        // The chord posts V down/up rather than physical Command-key events.
        XCTAssertEqual(events.map(\.type), [.keyDown, .keyUp])
        // Command has to be the only modifier. A leaked Shift, Option, Control, or Fn
        // turns Cmd+V into a different shortcut, and a bare V is what inserts "v".
        XCTAssertEqual(events[0].flags, [.maskCommand, CGEventFlags(rawValue: UInt64(NX_DEVICELCMDKEYMASK))])
        XCTAssertEqual(events[1].flags, [.maskCommand, CGEventFlags(rawValue: UInt64(NX_DEVICELCMDKEYMASK))])
    }

    func testPasteSequenceIsInvisibleToTheHotkeyTap() throws {
        let events = SystemPasteCommandPoster.makePasteEvents()
        XCTAssertEqual(events.count, 2)
        for event in events {
            XCTAssertTrue(GlobalHotkeyManager.isSynthesizedTypingEvent(event))
        }
    }

    // MARK: - Paste read-back after a fast manual send

    func testReadBackStandsDownWhenUserActsAfterPaste() {
        // Return pressed 0.4 s after the paste; the verdict arrives at 1.5 s.
        XCTAssertTrue(PasteVerifier.userActedAfterPaste(secondsSinceLastInput: 1.1, secondsSincePaste: 1.5))
        // Return pressed almost immediately.
        XCTAssertTrue(PasteVerifier.userActedAfterPaste(secondsSinceLastInput: 1.4, secondsSincePaste: 1.5))
    }

    func testReadBackStillReportsWhenNothingHappenedSinceThePaste() {
        // The last input is our own synthesized V at the paste instant.
        XCTAssertFalse(PasteVerifier.userActedAfterPaste(secondsSinceLastInput: 1.5, secondsSincePaste: 1.5))
        XCTAssertFalse(PasteVerifier.userActedAfterPaste(secondsSinceLastInput: 1.48, secondsSincePaste: 1.5))
        // The last input was long before the paste.
        XCTAssertFalse(PasteVerifier.userActedAfterPaste(secondsSinceLastInput: 30, secondsSincePaste: 1.5))
    }

    func testImmediateStopCompletionRequiresTerminalPhraseAndSilence() {
        let arguments = (
            text: "Ready, send it.",
            phrase: "send it",
            spokenSendEnabled: true
        )

        XCTAssertFalse(
            SpokenSendParser.canCompleteImmediateStop(
                arguments.text,
                phrase: arguments.phrase,
                spokenSendEnabled: arguments.spokenSendEnabled,
                quietDuration: 0
            )
        )
        XCTAssertTrue(
            SpokenSendParser.canCompleteImmediateStop(
                arguments.text,
                phrase: arguments.phrase,
                spokenSendEnabled: arguments.spokenSendEnabled,
                quietDuration: SpokenSendParser.immediateStopRequiredSilenceDuration
            )
        )
    }

    func testImmediateStopCompletionCancelsForContinuedSpeech() {
        XCTAssertFalse(
            SpokenSendParser.canCompleteImmediateStop(
                "Ready, send it after I finish this sentence.",
                phrase: "send it",
                spokenSendEnabled: true,
                quietDuration: 2
            )
        )
    }

    /// Steady room noise used to cancel every countdown 0.35 s in, and the next identical preview
    /// restarted it, so Spoken Send never sent. Noise must never hold a send back.
    func testSteadyRoomNoiseNeverHoldsTheSendBack() {
        let gate = SpokenSendQuietGate()
        gate.restart(at: 0)
        var time = 0.0
        // The tail of "send it", then a fan or hum well above the old fixed threshold.
        while time < 0.2 {
            gate.observe(0.7, at: time)
            time += 0.01
        }
        var wobble = 0
        while time < 1.5 {
            wobble += 1
            gate.observe(0.25 + (wobble % 3 == 0 ? 0.02 : -0.01), at: time)
            time += 0.01
        }
        XCTAssertEqual(gate.remainingQuiet(now: 1.5), 0, "Room noise is quiet")
        XCTAssertTrue(
            SpokenSendParser.canCompleteImmediateStop(
                "Ready, send it.",
                phrase: "send it",
                spokenSendEnabled: true,
                quietDuration: 1.5 - gate.lastVoiceAt
            ),
            "Unchanged words over room noise send"
        )
    }

    /// The room is learned for the whole recording, so speech carrying on past the phrase still
    /// counts as a voice instead of becoming the room when the countdown starts.
    func testSpeechThatCarriesOnPastThePhraseStillHoldsTheSend() {
        let gate = SpokenSendQuietGate()
        gate.restart(at: 0)
        var time = 0.0
        while time < 3 {
            // Words and pauses over a quiet room.
            gate.observe(Int(time * 4) % 3 == 0 ? 0.12 : 0.7, at: time)
            time += 0.01
        }
        gate.beginCountdown(armedWords: 4)
        XCTAssertEqual(gate.armedWords, 4)
        while time < 4 {
            gate.observe(0.7, at: time)
            time += 0.01
        }
        XCTAssertGreaterThan(gate.remainingQuiet(now: 4), 0, "Talking on after the phrase is a voice, not the room")
        XCTAssertFalse(gate.recognitionCaughtUp, "Those words must reach a preview before anything sends")
    }

    /// A preview is published after decoding, so it can arrive after speech it doesn't contain.
    /// Only the time its audio was taken counts; a voice after the phrase holds the send until a
    /// preview made from later audio shows whether words were said.
    func testOnlyPreviewsMadeFromLaterAudioLetTheSendFinish() {
        let gate = SpokenSendQuietGate()
        gate.restart(at: 0)
        gate.observe(0.1, at: 0.5)
        gate.notePreview(capturedAt: 1.0)
        gate.beginCountdown(armedWords: 3)
        XCTAssertTrue(gate.recognitionCaughtUp, "Nothing said since the phrase's audio: a short quiet is enough")
        gate.observe(0.8, at: 1.2)
        XCTAssertFalse(gate.recognitionCaughtUp, "Even a short word right after the phrase must reach a preview first")
        gate.notePreview(capturedAt: 1.21)
        XCTAssertTrue(gate.recognitionCaughtUp)

        // Audio taken at 1.25 s, speech again at 1.49 s, the preview lands at 1.50 s.
        gate.notePreview(capturedAt: 1.25)
        gate.observe(0.8, at: 1.49)
        XCTAssertFalse(gate.recognitionCaughtUp, "A late preview of earlier audio can't settle newer speech")
        XCTAssertFalse(
            SpokenSendParser.canCompleteImmediateStop(
                "Ready, send it.",
                phrase: "send it",
                spokenSendEnabled: true,
                quietDuration: 2,
                recognitionCaughtUp: gate.recognitionCaughtUp
            ),
            "Speaking briefly and pausing never sends before those words are recognized"
        )
        gate.notePreview(capturedAt: 1.3)
        XCTAssertFalse(gate.recognitionCaughtUp, "An older capture never replaces a newer one")
        gate.notePreview(capturedAt: 1.6)
        XCTAssertTrue(gate.recognitionCaughtUp, "A preview of later audio shows whether words were said")
        XCTAssertTrue(
            SpokenSendParser.canCompleteImmediateStop(
                "Ready, send it.",
                phrase: "send it",
                spokenSendEnabled: true,
                quietDuration: SpokenSendParser.immediateStopRequiredSilenceDuration,
                recognitionCaughtUp: gate.recognitionCaughtUp
            ),
            "A cough with no new words still sends"
        )
        XCTAssertFalse(
            SpokenSendParser.canCompleteImmediateStop(
                "Ready, send it and one more thing",
                phrase: "send it",
                spokenSendEnabled: true,
                quietDuration: 2,
                recognitionCaughtUp: true,
                armedText: "Ready, send it."
            ),
            "New words cancel it"
        )
        XCTAssertGreaterThan(SpokenSendParser.longestWaitForRecognition, 1.0, "Longer than the slowest live-preview update")

        // A countdown that gave up is not restarted by identical previews, only by new words.
        XCTAssertTrue(gate.mayCountDown(armedWords: 3))
        gate.setAside(armedWords: 3)
        XCTAssertFalse(gate.mayCountDown(armedWords: 3))
        XCTAssertTrue(gate.mayCountDown(armedWords: 5))
        gate.restart(at: 10)
        XCTAssertTrue(gate.mayCountDown(armedWords: 3), "A new recording starts clean")
    }

    func testLiteralEscapeKeepsPhraseWithoutSending() {
        XCTAssertEqual(
            SpokenSendParser.parse("Please type literal send it.", phrase: "send it", enabled: true),
            SpokenSendParseResult(text: "Please type send it", shouldSend: false)
        )
    }

    func testLiteralEscapeBeforeRepeatedCommandKeepsOnePhraseAndSends() {
        XCTAssertEqual(
            SpokenSendParser.parse("Please type literal send it, send it.", phrase: "send it", enabled: true),
            SpokenSendParseResult(text: "Please type send it.", shouldSend: true)
        )
    }

    func testPhraseOnlySubmitsExistingDraftWithoutInsertingCommand() {
        XCTAssertEqual(
            SpokenSendParser.parse("Send it", phrase: "send it", enabled: true),
            SpokenSendParseResult(text: "", shouldSend: true)
        )
    }

    func testCustomPhraseAllowsFlexibleWhitespaceAndCase() {
        XCTAssertEqual(
            SpokenSendParser.parse("Looks good. PLEASE   SUBMIT", phrase: "please submit", enabled: true),
            SpokenSendParseResult(text: "Looks good.", shouldSend: true)
        )
    }

    func testAvailableSendCommandsMapToExpectedFlags() {
        XCTAssertEqual(SettingsStore.SpokenSendKey.enter.eventFlags, [])
        XCTAssertEqual(SettingsStore.SpokenSendKey.shiftEnter.eventFlags, .maskShift)
        XCTAssertEqual(SettingsStore.SpokenSendKey.commandEnter.eventFlags, .maskCommand)
    }

    func testGeneratedSendCommandsAreExcludedFromFluidVoiceHotkeys() throws {
        for key in SettingsStore.SpokenSendKey.allCases {
            let event = try XCTUnwrap(
                CGEvent(
                    keyboardEventSource: nil,
                    virtualKey: 36,
                    keyDown: true
                )
            )
            event.flags = key.eventFlags
            event.setIntegerValueField(
                .eventSourceUserData,
                value: TypingService.synthesizedEventUserData
            )

            XCTAssertTrue(
                GlobalHotkeyManager.isSynthesizedTypingEvent(event),
                "\(key.displayName) must bypass FluidVoice hotkey matching"
            )
        }

        let physicalEvent = try XCTUnwrap(
            CGEvent(
                keyboardEventSource: nil,
                virtualKey: 36,
                keyDown: true
            )
        )
        XCTAssertFalse(GlobalHotkeyManager.isSynthesizedTypingEvent(physicalEvent))
    }

    func testSendIsRejectedAfterAnyInputSinceTheDestinationWasChosen() {
        func allowed(observedSince: TimeInterval? = 5, key: TimeInterval = 0, click: TimeInterval = 0) -> Bool {
            TypingService.userInputAllowsSend(
                since: 20,
                keyDownsObservedSince: observedSince,
                lastKeyDownAt: key,
                lastMouseDownAt: click
            )
        }
        XCTAssertTrue(allowed())
        XCTAssertTrue(allowed(key: 12, click: 19.99), "Input before the stop request chose the destination")
        XCTAssertFalse(allowed(click: 20.05), "A click right after stop can switch chats")
        XCTAssertFalse(allowed(key: 20.05), "A key press right after stop can switch chats")
        XCTAssertFalse(allowed(key: 12, click: 21))
        XCTAssertFalse(allowed(observedSince: nil), "Unobserved key presses are not proof of no input")
        XCTAssertFalse(allowed(observedSince: 20.5), "Observation restarted after the destination was chosen")
    }

    @MainActor
    func testKeyPressesThatReachTheAppAreRecordedOnEveryPath() throws {
        let previous = TypingService.lastKeyDownPassedToAppAt
        defer { TypingService.lastKeyDownPassedToAppAt = previous }
        let shortcut = HotkeyShortcut(keyCode: 29, modifierFlags: [.control, .command])
        var isEditingShortcut = false
        let manager = GlobalHotkeyManager(
            asrService: ASRService(),
            primaryShortcuts: [shortcut],
            promptModeShortcut: shortcut,
            commandModeShortcut: nil,
            rewriteModeShortcut: shortcut,
            promptModeShortcutEnabled: false,
            commandModeShortcutEnabled: false,
            rewriteModeShortcutEnabled: false,
            isShortcutCaptureActiveProvider: { isEditingShortcut },
            isSessionLockedProvider: { false }
        )
        func isRecorded(flags: CGEventFlags = [], isSynthesized: Bool = false) throws -> Bool {
            TypingService.lastKeyDownPassedToAppAt = 0
            let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 29, keyDown: true))
            event.flags = flags
            if isSynthesized {
                event.setIntegerValueField(.eventSourceUserData, value: TypingService.synthesizedEventUserData)
            }
            _ = manager.handleKeyEvent(type: .keyDown, event: event)
            return TypingService.lastKeyDownPassedToAppAt > 0
        }
        XCTAssertTrue(try isRecorded())
        XCTAssertFalse(try isRecorded(isSynthesized: true), "FluidVoice's own typing is not user input")
        XCTAssertFalse(try isRecorded(flags: [.maskControl, .maskCommand]), "A consumed shortcut never reaches the app")
        isEditingShortcut = true
        XCTAssertTrue(try isRecorded(), "Keys still reach other apps while a shortcut is being edited")
    }

    @MainActor
    func testSendDestinationTimeFollowsTheFieldThatReceivesTheText() {
        func chosenAt(readsContextFromFocusedField: Bool) -> TimeInterval {
            DictationStopSnapshot.capture(
                target: nil,
                appInfo: (name: "Discord", bundleId: "com.hnc.Discord", windowTitle: ""),
                slot: .primary,
                precedingText: "",
                readsContextFromFocusedField: readsContextFromFocusedField
            ).destinationChosenAt(recordingStartedAt: 10, stopRequestedAt: 20)
        }
        XCTAssertEqual(chosenAt(readsContextFromFocusedField: true), 20)
        XCTAssertEqual(chosenAt(readsContextFromFocusedField: false), 10, "The starting field was chosen when recording started")
    }

    func testSendObservationEndsWithItsOwnRecordingOnly() async {
        let monitor = SecureInputMonitor()
        let old = monitor.start(enabled: true, isRecording: true)
        let current = monitor.start(enabled: true, isRecording: true)
        monitor.stop(startedAt: old)
        if !IsSecureEventInputEnabled() { XCTAssertNotNil(monitor.clearSince()) }
        monitor.stop(startedAt: current)
        XCTAssertNil(monitor.clearSince())
        _ = monitor.start(enabled: false, isRecording: true)
        XCTAssertNil(monitor.clearSince())
        let unknown = await TypingService.needsSendInputCheck(pid: nil)
        XCTAssertTrue(unknown)
    }

    func testSecureInputHistoryRemembersInterruptionsThatEndedBeforeDelivery() {
        func clearSince(_ samples: [(at: TimeInterval, isEnabled: Bool)]) -> TimeInterval? {
            var history = SecureInputMonitor.History()
            samples.forEach { history.record(isEnabled: $0.isEnabled, at: $0.at) }
            return history.clearSince
        }
        XCTAssertNil(clearSince([]))
        XCTAssertEqual(clearSince([(10, false), (10.05, false), (10.1, false)]), 10)
        XCTAssertNil(clearSince([(10, false), (10.05, true)]))
        XCTAssertEqual(clearSince([(10, false), (10.05, true), (10.1, false), (10.15, false)]), 10.1, "It was on, then off again")
        XCTAssertEqual(clearSince([(10, true), (10.05, false)]), 10.05, "It was on when the recording started")
        XCTAssertEqual(clearSince([(10, false), (11, false)]), 11, "A sampling gap could hide an interruption")
    }

    func testProcessIDIsResolvedOnlyFromOneExactExecutable() async {
        let discord = "/Users/me/Library/Application Support/discord/app-1/Discord.app/Contents/MacOS/Discord"
        func resolve(_ processes: [(pid: pid_t, path: String)]) -> pid_t? {
            DictationAccessibilityPreparationWorker.processID(executablePath: discord, in: processes)
        }
        XCTAssertEqual(resolve([(1, "/sbin/launchd"), (42, discord), (43, discord + " Helper")]), 42)
        XCTAssertNil(resolve([(1, "/sbin/launchd")]))
        XCTAssertNil(resolve([(42, discord), (43, discord)]), "Two copies are ambiguous")

        let worker = DictationAccessibilityPreparationWorker()
        let reported = await worker.processID(reported: 7, executablePath: nil)
        XCTAssertEqual(reported, 7, "A valid PID is used unchanged")
        let unknown = await worker.processID(reported: -1, executablePath: nil)
        XCTAssertNil(unknown)
    }

    func testPostInsertionActionRequiresExactNonSecureFocus() {
        XCTAssertTrue(
            TypingService.canDispatchPostInsertionAction(
                preferredTargetPID: 42,
                requiredTargetPID: 42,
                isSecureTextField: false,
                modifiersReleased: true,
                exactFocusIsActive: true
            )
        )
        XCTAssertFalse(
            TypingService.canDispatchPostInsertionAction(
                preferredTargetPID: 42,
                requiredTargetPID: 43,
                isSecureTextField: false,
                modifiersReleased: true,
                exactFocusIsActive: true
            )
        )
        XCTAssertFalse(
            TypingService.canDispatchPostInsertionAction(
                preferredTargetPID: 42,
                requiredTargetPID: 42,
                isSecureTextField: true,
                modifiersReleased: true,
                exactFocusIsActive: true
            )
        )
        XCTAssertFalse(
            TypingService.canDispatchPostInsertionAction(
                preferredTargetPID: 42,
                requiredTargetPID: 42,
                isSecureTextField: false,
                modifiersReleased: false,
                exactFocusIsActive: true
            )
        )
        XCTAssertFalse(
            TypingService.canDispatchPostInsertionAction(
                preferredTargetPID: 42,
                requiredTargetPID: 42,
                isSecureTextField: false,
                modifiersReleased: true,
                exactFocusIsActive: false
            )
        )
    }

    func testDeliveryOutcomesReportInsertionAndSendSeparately() {
        XCTAssertTrue(TypingService.DeliveryOutcome.insertedAndActionDispatched.didInsert)
        XCTAssertTrue(TypingService.DeliveryOutcome.insertedAndActionDispatched.didDispatchAction)
        XCTAssertTrue(TypingService.DeliveryOutcome.actionDispatched.didDispatchAction)
        XCTAssertFalse(TypingService.DeliveryOutcome.actionDispatched.didInsert)
        XCTAssertTrue(TypingService.DeliveryOutcome.insertedActionSuppressed.didInsert)
        XCTAssertFalse(TypingService.DeliveryOutcome.insertedActionSuppressed.didDispatchAction)
    }

    func testHeldModifierDoesNotBlockSafeTextInsertionBeforeSendDecision() {
        XCTAssertTrue(
            TypingService.canInsertBeforePostInsertionAction(
                preferredTargetPID: 42,
                requiredTargetPID: 42,
                isSecureTextField: false,
                exactFocusIsActive: true
            )
        )
        XCTAssertFalse(
            TypingService.canInsertBeforePostInsertionAction(
                preferredTargetPID: 42,
                requiredTargetPID: 41,
                isSecureTextField: false,
                exactFocusIsActive: true
            )
        )
        XCTAssertFalse(
            TypingService.canInsertBeforePostInsertionAction(
                preferredTargetPID: 42,
                requiredTargetPID: 42,
                isSecureTextField: true,
                exactFocusIsActive: true
            )
        )
        XCTAssertFalse(
            TypingService.canInsertBeforePostInsertionAction(
                preferredTargetPID: 42,
                requiredTargetPID: 42,
                isSecureTextField: false,
                exactFocusIsActive: false
            )
        )
    }

    func testOverlayIndicatorVisibilityCoversEveryActiveState() {
        XCTAssertFalse(SpokenSendIndicatorState.hidden.isVisible)
        XCTAssertTrue(SpokenSendIndicatorState.detected.isVisible)
        XCTAssertTrue(SpokenSendIndicatorState.countingDown.isVisible)
        XCTAssertTrue(SpokenSendIndicatorState.sending.isVisible)
        XCTAssertTrue(SpokenSendIndicatorState.sent.isVisible)
        XCTAssertTrue(SpokenSendIndicatorState.failed.isVisible)
    }

    @MainActor
    func testSettingsBackupIncludesSpokenSendConfiguration() async throws {
        let settings = SettingsStore.shared
        let originalEnabled = settings.spokenSendEnabled
        let originalPhrase = settings.spokenSendPhrase
        let originalKey = settings.spokenSendKey
        let originalWait = settings.spokenSendWait
        defer {
            settings.spokenSendEnabled = originalEnabled
            settings.spokenSendPhrase = originalPhrase
            settings.spokenSendKey = originalKey
            settings.spokenSendWait = originalWait
        }

        settings.spokenSendEnabled = true
        settings.spokenSendPhrase = "ship it"
        settings.spokenSendKey = .commandEnter
        settings.spokenSendWait = .long

        let document = try await BackupService.shared.makeBackupDocument()
        XCTAssertEqual(document.settings.spokenSendEnabled, true)
        XCTAssertEqual(document.settings.spokenSendPhrase, "ship it")
        XCTAssertEqual(document.settings.spokenSendKey, .commandEnter)
        XCTAssertEqual(document.settings.spokenSendWait, .long)
    }
}

@MainActor
final class DictationAutoSendTests: XCTestCase {
    func testAutoSendIndicatorIsIndependentOfSpokenSendAndSurvivesProcessing() {
        let state = NotchContentState.shared
        let previous = (state.isAutoSendArmed, state.mode, state.isProcessing, state.spokenSendIndicatorState, state.isAIProcessingFailureVisible, state.isTextDeliveryFailureVisible)
        defer {
            state.isAutoSendArmed = previous.0
            state.mode = previous.1
            state.isProcessing = previous.2
            state.setSpokenSendIndicatorState(previous.3)
            state.isAIProcessingFailureVisible = previous.4
            state.isTextDeliveryFailureVisible = previous.5
        }
        state.isAutoSendArmed = false
        state.mode = .dictation
        state.setSpokenSendIndicatorState(.hidden)
        state.isAIProcessingFailureVisible = false
        state.isTextDeliveryFailureVisible = false
        XCTAssertEqual(state.sendIndicatorState(spokenSendEnabled: false), .hidden)
        state.isAutoSendArmed = true
        XCTAssertEqual(state.sendIndicatorState(spokenSendEnabled: false), .detected)
        state.setProcessing(true)
        state.setSpokenSendIndicatorState(.detected)
        XCTAssertEqual(state.sendIndicatorState(spokenSendEnabled: false), .detected)
        state.setSpokenSendIndicatorState(.hidden)
        XCTAssertEqual(state.sendIndicatorState(spokenSendEnabled: false), .detected)
        for phase: SpokenSendIndicatorState in [.sending, .sent, .failed] {
            state.setSpokenSendIndicatorState(phase)
            XCTAssertEqual(state.sendIndicatorState(spokenSendEnabled: false), phase)
        }
        state.setSpokenSendIndicatorState(.hidden)
        state.isAIProcessingFailureVisible = true
        XCTAssertEqual(state.sendIndicatorState(spokenSendEnabled: false), .hidden)
        state.isAIProcessingFailureVisible = false
        for mode: OverlayMode in [.command, .edit, .rewrite, .write] {
            state.mode = mode
            XCTAssertEqual(state.sendIndicatorState(spokenSendEnabled: true), .hidden)
        }
        state.mode = .dictation
        state.isAutoSendArmed = false
        XCTAssertEqual(state.sendIndicatorState(spokenSendEnabled: false), .hidden)
        state.setSpokenSendIndicatorState(.detected)
        XCTAssertEqual(state.sendIndicatorState(spokenSendEnabled: true), .detected)
        XCTAssertEqual(state.sendIndicatorState(spokenSendEnabled: false), .hidden)
    }

    func testPostInsertionWaitHonorsCancellationBeforeAndDuringThePause() async {
        var valid = false
        var waits = 0
        let rejectedBefore = await TypingService.preparePostInsertionAction(wait: { waits += 1 }, isOutputValid: { valid })
        XCTAssertFalse(rejectedBefore)
        XCTAssertEqual(waits, 0)

        valid = true
        let rejectedDuring = await TypingService.preparePostInsertionAction(wait: {
            waits += 1
            await Task.yield()
            valid = false
        }, isOutputValid: { valid })
        XCTAssertFalse(rejectedDuring, "Escape during the review pause must suppress Enter")
        XCTAssertEqual(waits, 1)

        valid = true
        let startedAt = ProcessInfo.processInfo.systemUptime
        let allowed = await TypingService.preparePostInsertionAction(wait: {
            try? await Task.sleep(for: .seconds(DictationAutoSendPolicy.sendDelay))
        }, isOutputValid: { valid })
        XCTAssertTrue(allowed)
        XCTAssertEqual(DictationAutoSendPolicy.sendDelay, 1)
        XCTAssertGreaterThanOrEqual(ProcessInfo.processInfo.systemUptime - startedAt, 0.95)
        let immediate = await TypingService.preparePostInsertionAction(wait: nil, isOutputValid: { valid })
        XCTAssertTrue(immediate, "Existing spoken-send callers require no review pause")
    }

    func testPreferencesDefaultOffAndPersistIndependentlyWithoutChangingBindings() throws {
        let suite = "DictationAutoSendTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("unchanged", forKey: "PrimaryDictationShortcuts")
        let store = DictationAutoSendPreferences(defaults: defaults)
        let first = HotkeyShortcut(keyCode: 61, modifierFlags: [])
        let second = HotkeyShortcut(keyCode: 58, modifierFlags: [])
        XCTAssertFalse(store.isEnabled(for: first))
        XCTAssertFalse(store.isEnabled(for: nil))
        store.shortcuts = [first, first]
        let reloaded = DictationAutoSendPreferences(defaults: defaults)
        XCTAssertEqual(reloaded.shortcuts, [first])
        XCTAssertTrue(reloaded.isEnabled(for: first))
        XCTAssertFalse(reloaded.isEnabled(for: second))
        store.shortcuts = [first, second]
        store.retain([second])
        XCTAssertFalse(store.isEnabled(for: first))
        XCTAssertTrue(store.isEnabled(for: second))
        XCTAssertEqual(defaults.string(forKey: "PrimaryDictationShortcuts"), "unchanged")
        defaults.set(Data("invalid".utf8), forKey: DictationAutoSendPreferences.key)
        XCTAssertFalse(store.isEnabled(for: second))
    }

    func testAutoSendOnlySendsNewTextOnNormalUncancelledDelivery() {
        for enabled in [false, true] {
            for cancelled in [false, true] {
                for route: ContentView.DictationOutputRoute in [.normal, .historyOnly, .onboardingSandbox] {
                    for text in ["", " \n", "A new sentence."] {
                        let result = DictationAutoSendPolicy.shouldSend(enabled: enabled, route: route, cancelled: cancelled, text: text)
                        XCTAssertEqual(result, enabled && !cancelled && route == .normal && text == "A new sentence.")
                    }
                }
            }
        }
        let ordinary = "I will send it tomorrow."
        XCTAssertTrue(DictationAutoSendPolicy.shouldSend(enabled: true, route: .normal, cancelled: false, text: ordinary))
        XCTAssertEqual(SpokenSendParser.parse(ordinary, phrase: "send it", enabled: false).text, ordinary)
    }

    func testHotkeyCallbacksIdentifyEachStartingShortcutInToggleAndHoldModes() async throws {
        let first = HotkeyShortcut(keyCode: 2, modifierFlags: [.control, .command])
        let second = HotkeyShortcut(keyCode: 3, modifierFlags: [.control, .command])
        for mode: HotkeyActivationMode in [.toggle, .hold] {
            let asr = ASRService()
            weak var currentManager: GlobalHotkeyManager?
            var observed: [HotkeyShortcut?] = []
            var stops = 0
            var started: XCTestExpectation?
            var stopped: XCTestExpectation?
            let onStart: () async -> Void = {
                observed.append(currentManager?.shortcutForCurrentRecordingAction(.transcription))
                asr.isRunning = true
                started?.fulfill()
            }
            let manager = GlobalHotkeyManager(
                asrService: asr,
                primaryShortcuts: [first, second],
                promptModeShortcut: first,
                commandModeShortcut: nil,
                rewriteModeShortcut: first,
                promptModeShortcutEnabled: false,
                commandModeShortcutEnabled: false,
                rewriteModeShortcutEnabled: false,
                startRecordingCallback: onStart,
                dictationModeCallback: onStart,
                stopAndProcessCallback: { _ in stops += 1; asr.isRunning = false; stopped?.fulfill() },
                isDictateRecordingProvider: { true },
                isSessionLockedProvider: { false }
            )
            currentManager = manager
            manager.setHotkeyMode(mode)
            defer { asr.isRunning = false }
            for shortcut in [first, second] {
                let start = self.expectation(description: "Start \(mode) \(shortcut.keyCode)")
                let stop = self.expectation(description: "Stop \(mode) \(shortcut.keyCode)")
                started = start
                stopped = stop
                let down = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: shortcut.keyCode, keyDown: true))
                down.flags = [.maskControl, .maskCommand]
                let up = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: shortcut.keyCode, keyDown: false))
                _ = manager.handleKeyEvent(type: .keyDown, event: down)
                if mode == .toggle { _ = manager.handleKeyEvent(type: .keyUp, event: up) }
                await self.fulfillment(of: [start], timeout: 3)
                XCTAssertEqual(try XCTUnwrap(observed.last), shortcut)
                XCTAssertNil(manager.shortcutForCurrentRecordingAction(.transcription), "Callback context must not leak into UI recording starts")
                if mode == .toggle { _ = manager.handleKeyEvent(type: .keyDown, event: down) }
                _ = manager.handleKeyEvent(type: .keyUp, event: up)
                await self.fulfillment(of: [stop], timeout: 3)
                XCTAssertFalse(asr.isRunning)
            }
            XCTAssertEqual(observed, [first, second])
            XCTAssertEqual(stops, 2)
        }
    }
}
