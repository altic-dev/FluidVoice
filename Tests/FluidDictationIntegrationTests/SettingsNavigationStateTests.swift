import AppKit
import Combine
@testable import FluidVoice_Debug
import SwiftUI
import XCTest

@MainActor
final class SettingsNavigationStateTests: XCTestCase {
    func testSettingsDocumentHeightFollowsWrappedRowsOnResize() throws {
        let viewport = SettingsPersistentScrollView(
            theme: .dark,
            colorScheme: .dark,
            searchScrollCoordinator: SettingsSearchScrollCoordinator(),
            searchScrollTarget: nil,
            searchScrollRequest: 0
        ) {
            VStack(alignment: .leading) {
                Text("Recording")
                ForEach(0..<12) { _ in
                    Text("Select the audio sources that should be included when you record this meeting.")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding()
        }
        let host = NSHostingView(rootView: viewport)
        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 650, height: 240),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }

        func scrollView(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
        }

        func documentHeight(at width: CGFloat) throws -> CGFloat {
            window.setContentSize(NSSize(width: width, height: 240))
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            host.layoutSubtreeIfNeeded()
            let scroll = try XCTUnwrap(scrollView(in: host))
            let document = try XCTUnwrap(scroll.documentView)
            XCTAssertEqual(document.bounds.width, scroll.contentSize.width, accuracy: 1)
            XCTAssertEqual(scroll.documentVisibleRect.minY, 0, accuracy: 1)
            return document.bounds.height
        }

        let wideHeight = try documentHeight(at: 650)
        XCTAssertGreaterThan(try documentHeight(at: 330), wideHeight)
        XCTAssertEqual(try documentHeight(at: 650), wideHeight, accuracy: 1)
    }

    func testFluidMeetHasASettingsDestinationEvenWhenDisabled() {
        var state = SettingsNavigationState()
        state.present(.fluidMeet, returningTo: .history)
        XCTAssertEqual(state.selectedSection?.title, "FluidMeet")
        XCTAssertEqual(SettingsSection.fluidMeet.searchTarget, .fluidMeet)
        XCTAssertEqual(SettingsSearchTarget.fluidMeet.section, .fluidMeet)
        XCTAssertEqual(SettingsSearchIndex.results(for: "disable meetings").first?.section, .fluidMeet)
        XCTAssertEqual(state.dismiss(), .history)
    }

    func testFluidMeetTogglePreservesDetectionPreferencesAndOnlyNotifiesOnChanges() {
        let defaults = UserDefaults.standard
        let original = defaults.object(forKey: "FluidMeetEnabled")
        defer { defaults.set(original, forKey: "FluidMeetEnabled") }
        defaults.removeObject(forKey: "FluidMeetEnabled")
        let settings = SettingsStore.shared
        let nativeDetection = settings.meetingAutoDetectEnabled
        let browserDetection = settings.meetingAutoDetectBrowserEnabled
        let recordingDefaults = defaults.object(forKey: "MeetingRecordingDefaults") as? Data
        var changes = 0
        let observation = NotificationCenter.default.publisher(for: .fluidMeetEnabledChanged)
            .sink { _ in changes += 1 }
        defer { observation.cancel() }

        XCTAssertTrue(settings.fluidMeetEnabled, "Existing users keep FluidMeet enabled")
        for _ in 0..<3 {
            settings.fluidMeetEnabled = false
            XCTAssertFalse(settings.fluidMeetEnabled)
            settings.fluidMeetEnabled = false
            settings.fluidMeetEnabled = true
            XCTAssertTrue(settings.fluidMeetEnabled)
        }
        XCTAssertEqual(changes, 6, "Repeated assignments must not restart detection")
        XCTAssertEqual(settings.meetingAutoDetectEnabled, nativeDetection)
        XCTAssertEqual(settings.meetingAutoDetectBrowserEnabled, browserDetection)
        XCTAssertEqual(defaults.object(forKey: "MeetingRecordingDefaults") as? Data, recordingDefaults)
    }

    func testPresentAndDismissRestoresPreviousAppDestination() {
        var state = SettingsNavigationState()

        state.present(.general, returningTo: .history)

        XCTAssertTrue(state.isPresented)
        XCTAssertEqual(state.selectedSection, .general)
        XCTAssertEqual(state.returnDestination, .history)
        XCTAssertEqual(state.dismiss(), .history)
        XCTAssertFalse(state.isPresented)
    }

    func testSpecificDeepLinkChangesSectionWithoutReplacingReturnDestination() {
        var state = SettingsNavigationState()
        state.present(.general, returningTo: .stats)

        state.present(.audio, returningTo: .customDictionary)

        XCTAssertEqual(state.selectedSection, .audio)
        XCTAssertEqual(state.returnDestination, .stats)
    }

    func testMissingReturnDestinationFallsBackToGettingStarted() {
        var state = SettingsNavigationState()

        state.present(.general, returningTo: nil)

        XCTAssertEqual(state.dismiss(), .welcome)
    }

    func testLeavingForAppDismissesSettings() {
        var state = SettingsNavigationState()
        state.present(.overlay, returningTo: .models)

        state.leaveForApp()

        XCTAssertFalse(state.isPresented)
        XCTAssertNil(state.selectedSection)
    }

    func testDetectsWhenNavigationLeavesDictationSettings() {
        var state = SettingsNavigationState()
        state.present(.dictation, returningTo: .welcome)

        XCTAssertTrue(state.isLeaving(.dictation, for: .audio))
        XCTAssertTrue(state.isLeaving(.dictation, for: nil))
        XCTAssertFalse(state.isLeaving(.dictation, for: .dictation))
    }

    func testCleanupStylesIsNoLongerASidebarPage() {
        let sidebarTitles = SidebarItem.allCases.map(\.title)
        XCTAssertTrue(sidebarTitles.contains("Speech & AI"))
        XCTAssertFalse(sidebarTitles.contains("AI Settings"))
        XCTAssertFalse(sidebarTitles.contains("Modes"))
        XCTAssertFalse(sidebarTitles.contains("Cleanup Styles"))
    }

    func testInactiveSettingsSearchResignsFirstResponder() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 80),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let searchField = NSSearchField(frame: NSRect(x: 20, y: 20, width: 200, height: 24))
        window.contentView?.addSubview(searchField)

        XCTAssertTrue(window.makeFirstResponder(searchField))
        XCTAssertNotNil(searchField.currentEditor())

        SidebarSearchField.resignFocusIfNeeded(from: searchField, isActive: false)

        XCTAssertNil(searchField.currentEditor())
    }

    func testCommandModeOnlyOwnsRecordingItStarted() {
        XCTAssertTrue(CommandModeRecordingOwnershipPolicy.ownsRecording(after: .started, isRunning: true))
        XCTAssertFalse(CommandModeRecordingOwnershipPolicy.ownsRecording(after: .started, isRunning: false))
        XCTAssertFalse(CommandModeRecordingOwnershipPolicy.ownsRecording(after: .alreadyActive, isRunning: true))
        XCTAssertFalse(CommandModeRecordingOwnershipPolicy.ownsRecording(after: .failed, isRunning: true))
    }

    func testCommandModeDeactivationNeverStopsUnownedRecording() {
        XCTAssertTrue(CommandModeRecordingOwnershipPolicy.shouldStopOnDeactivate(
            ownsRecording: true,
            isRunning: true
        ))
        XCTAssertFalse(CommandModeRecordingOwnershipPolicy.shouldStopOnDeactivate(
            ownsRecording: false,
            isRunning: true
        ))
        XCTAssertFalse(CommandModeRecordingOwnershipPolicy.shouldStopOnDeactivate(
            ownsRecording: true,
            isRunning: false
        ))
        XCTAssertTrue(CommandModeRecordingOwnershipPolicy.shouldStopAfterStart(
            ownsRecording: true,
            isPresentationActive: false
        ))
        XCTAssertFalse(CommandModeRecordingOwnershipPolicy.shouldStopAfterStart(
            ownsRecording: false,
            isPresentationActive: false
        ))
    }

    func testSettingsSectionsHaveStableTitlesAndIcons() {
        XCTAssertEqual(
            SettingsSection.allCases.map(\.title),
            ["General", "FluidMeet", "Dictation", "Dictation Formatting", "Shortcuts", "Notifications", "Audio", "Overlay", "Data & Diagnostics", "Experimental"]
        )
        XCTAssertTrue(SettingsSection.allCases.allSatisfy { !$0.systemImage.isEmpty })
        XCTAssertEqual(SettingsSection.overlay.systemImage, "rectangle.on.rectangle")
    }

    func testShortcutSearchRoutesToDedicatedPageWithoutMovingDictationOptions() {
        XCTAssertEqual(SettingsSearchIndex.results(for: "Primary Dictation Shortcuts").first?.section, .shortcuts)
        XCTAssertEqual(SettingsSearchIndex.results(for: "Copy to Clipboard").first?.section, .dictation)
        XCTAssertEqual(SettingsSearchTarget.commandModeShortcut.section, .shortcuts)
        var state = SettingsNavigationState()
        state.present(.shortcuts, returningTo: .models)
        XCTAssertTrue(state.isLeaving(.shortcuts, for: .dictation))
        XCTAssertEqual(state.dismiss(), .models)
    }

    func testFormattingSearchRoutesToDedicatedSection() {
        XCTAssertEqual(SettingsSearchIndex.results(for: "Dictation Formatting").first?.section, .dictationFormatting)
        XCTAssertEqual(SettingsSearchIndex.results(for: "Text Formatting").first?.section, .dictationFormatting)
        XCTAssertEqual(SettingsSearchIndex.results(for: "Spoken Formatting").first?.section, .dictationFormatting)
        XCTAssertEqual(SettingsSearchIndex.results(for: "Remove Filler Words").first?.section, .dictationFormatting)
        XCTAssertEqual(SettingsSearchTarget.copyToClipboard.section, .dictation)
        // Settings about how shortcuts are pressed and how messages are sent live on the Shortcuts page.
        XCTAssertEqual(SettingsSearchTarget.activationMode.section, .shortcuts)
        XCTAssertEqual(SettingsSearchTarget.holdSpaceToMute.section, .shortcuts)
        XCTAssertEqual(SettingsSearchTarget.spokenSend.section, .shortcuts)
        XCTAssertEqual(SettingsSearchIndex.results(for: "Spoken Send").first?.section, .shortcuts)
        XCTAssertEqual(SettingsSearchIndex.results(for: "Press Style").first?.section, .shortcuts)
        XCTAssertEqual(SettingsSearchTarget.inputDevicePriority.section, .audio)
    }

    func testSettingsSearchRanksExactTitleAheadOfRelatedTerms() {
        let results = SettingsSearchIndex.results(for: "Copy to Clipboard")

        XCTAssertEqual(results.first?.target, .copyToClipboard)
        XCTAssertTrue(results.contains { $0.target == .textInsertionMode })
    }

    func testSettingsSearchNormalizesCaseAndDiacritics() {
        let results = SettingsSearchIndex.results(for: "ACCÉNT COLOR")

        XCTAssertEqual(results.first?.target, .accentColor)
    }

    func testTranscriptionSoundsSearchOpensDictationSettings() {
        XCTAssertEqual(SettingsSearchTarget.transcriptionSounds.section, .dictation)
        XCTAssertTrue(SettingsSearchIndex.results(for: "transcription sounds").contains {
            $0.target == .transcriptionSounds && $0.section == .dictation
        })
    }

    func testSettingsSearchMatchesPrefixesAliasesAndMultipleWords() {
        XCTAssertEqual(SettingsSearchIndex.results(for: "start").first?.target, .launchAtStartup)
        XCTAssertEqual(SettingsSearchIndex.results(for: "meeting shortcut").first?.target, .meetingRecordingShortcut)
        XCTAssertTrue(SettingsSearchIndex.results(for: "mic").contains { $0.target == .inputDevicePriority })
        XCTAssertEqual(SettingsSearchIndex.results(for: "audio device").first?.section, .audio)
    }

    func testSettingsSearchToleratesRepresentativeTypos() {
        XCTAssertTrue(SettingsSearchIndex.results(for: "microfone").contains { $0.target == .microphonePermission })
        XCTAssertEqual(SettingsSearchIndex.results(for: "clipbord").first?.target, .copyToClipboard)
        XCTAssertEqual(SettingsSearchIndex.results(for: "hot ky").first?.target, .globalHotkey)
    }

    func testSettingsSearchRejectsUnrelatedShortQuery() {
        XCTAssertTrue(SettingsSearchIndex.results(for: "zz").isEmpty)
    }

    func testSettingsSearchKeepsSectionsInNavigationOrder() {
        XCTAssertEqual(
            SettingsSearchIndex.matchingSections(for: "mic"),
            [.dictation, .shortcuts, .notifications, .audio]
        )
    }

    func testSettingsSearchPreservesMatchingSectionAndFallsBackToBestResult() {
        let results = SettingsSearchIndex.results(for: "mic")

        XCTAssertEqual(
            SettingsSearchIndex.preferredSection(current: .audio, results: results),
            .audio
        )
        XCTAssertEqual(
            SettingsSearchIndex.preferredSection(current: .general, results: results),
            results.first?.section
        )
        XCTAssertEqual(SettingsSearchIndex.preferredSection(current: .audio, results: []), .audio)
    }

    func testSettingsSearchOmitsTargetsUnavailableInTheCurrentState() {
        let availability = SettingsSearchAvailability(
            microphoneAuthorized: true,
            accessibilityEnabled: true,
            savesTranscriptionHistory: false,
            savesAudioWithTranscriptionHistory: false,
            overlayAtBottom: false,
            privateAIAvailable: false,
            isSnowfallSeason: false
        )

        let permissionTargets = SettingsSearchIndex.results(
            for: "permission",
            availability: availability
        ).map(\.target)

        XCTAssertFalse(permissionTargets.contains(.microphonePermission))
        XCTAssertFalse(permissionTargets.contains(.accessibilityPermission))
        XCTAssertFalse(SettingsSearchIndex.results(
            for: "audio storage",
            availability: availability
        ).contains { $0.target == .audioStorage })
        XCTAssertFalse(SettingsSearchIndex.results(
            for: "bottom offset",
            availability: availability
        ).contains { $0.target == .bottomOffset })
    }

    func testAnalyticsToggleWaitsForConfirmationAndEnablesImmediately() {
        var writes: [Bool] = []
        var sharing = true
        var confirming: AnalyticsReport?
        let toggle = SettingsView.analyticsToggleBinding(
            for: .daily,
            sharing: Binding(get: { sharing }, set: { sharing = $0; writes.append($0) }),
            confirmingOptOut: Binding(get: { confirming }, set: { confirming = $0 })
        )

        toggle.wrappedValue = false
        XCTAssertEqual(confirming, .daily)
        XCTAssertTrue(toggle.wrappedValue)
        toggle.wrappedValue = false
        toggle.wrappedValue = true
        confirming = nil
        XCTAssertTrue(toggle.wrappedValue)
        XCTAssertTrue(writes.isEmpty)

        sharing = false
        toggle.wrappedValue = true
        XCTAssertTrue(sharing)
        XCTAssertNil(confirming)
        XCTAssertEqual(writes, [true])
    }

    func testAnalyticsPrivacyIsSearchableRegardlessOfAccessibilityPermission() {
        for granted in [false, true] {
            let availability = SettingsSearchAvailability(
                microphoneAuthorized: false,
                accessibilityEnabled: granted,
                savesTranscriptionHistory: false,
                savesAudioWithTranscriptionHistory: false,
                overlayAtBottom: false,
                privateAIAvailable: false,
                isSnowfallSeason: false
            )
            for query in ["Share daily usage", "Share Analytics", "Share Detailed Analytics", "detailed anonymous analytics", "GeoIP", "RAM", "approximate location"] {
                XCTAssertTrue(
                    SettingsSearchIndex.results(for: query, availability: availability)
                        .contains { $0.target == .analyticsPrivacy },
                    query
                )
            }
        }
    }

    func testSettingsSearchOmitsControlsHiddenWithoutAccessibility() {
        let availability = SettingsSearchAvailability(
            microphoneAuthorized: true,
            accessibilityEnabled: false,
            savesTranscriptionHistory: true,
            savesAudioWithTranscriptionHistory: true,
            overlayAtBottom: true,
            privateAIAvailable: false,
            isSnowfallSeason: false
        )
        let gatedTargets: [(SettingsSearchTarget, String)] = [
            (.primaryDictationShortcuts, "primary dictation shortcuts"),
            (.commandModeShortcut, "command mode shortcut"),
            (.editModeShortcut, "edit mode shortcut"),
            (.cancelRecordingShortcut, "cancel recording shortcut"),
            (.pasteLastTranscriptionShortcut, "paste last transcription shortcut"),
            (.activationMode, "activation mode"),
            (.holdSpaceToMute, "hold space to mute"),
            (.copyToClipboard, "copy to clipboard"),
            (.textInsertionMode, "text insertion mode"),
            (.spokenSend, "spoken send"),
            (.transcriptionHistory, "save transcription history"),
            (.audioHistory, "save audio with history"),
            (.audioStorage, "audio storage"),
            (.usageStreak, "usage streak"),
            (.skipSilentRecordings, "skip silent recordings"),
            (.pauseMedia, "pause media during transcription"),
            (.dictionarySuggestions, "dictionary suggestions"),
        ]

        for (target, query) in gatedTargets {
            XCTAssertFalse(
                SettingsSearchIndex.results(for: query, availability: availability)
                    .contains { $0.target == target },
                "\(target) is not rendered without Accessibility permission"
            )
        }
    }
}
