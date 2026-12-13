#!/usr/bin/env python3
"""Exercise the production meeting backup handlers without hardware or app defaults."""
import argparse
import os
from pathlib import Path
import subprocess
import tempfile

from swift_source import declaration

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "Sources/Fluid/UI/MeetingTranscriptionView.swift"


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline-ref", help="Optional pre-fix git ref for reproduction checks")
    args = parser.parse_args()
    developer_dir = os.environ.get("DEVELOPER_DIR") or subprocess.check_output(
        ["xcode-select", "-p"], text=True, timeout=10
    ).strip()
    if not ("Xcode" in developer_dir and developer_dir.endswith(".app/Contents/Developer")):
        raise SystemExit("Set DEVELOPER_DIR to a full installed Xcode before running tests.")
    env = {**os.environ, "DEVELOPER_DIR": developer_dir}
    source = SOURCE.read_text()
    baseline = None
    if args.baseline_ref:
        baseline = subprocess.check_output(
            ["git", "show", f"{args.baseline_ref}:Sources/Fluid/UI/MeetingTranscriptionView.swift"],
            cwd=ROOT, text=True, timeout=10,
        )
        assert "settingsBackupDidRestore" not in baseline
    assert "AppPageHost(\n" in (ROOT / "Sources/Fluid/ContentView.swift").read_text()
    assert ".onReceive(NotificationCenter.default.publisher(for: .settingsBackupDidRestore))" in source
    assert ".onChange(of: self.canRefreshSetupAfterBackupRestore)" in source
    mode_observer = declaration(source, ".onChange(of: self.setupDraft.mode)")
    assert "Task { await self.refreshSources(requestPermissions: false) }" in mode_observer
    cancel = declaration(source, "private func cancelMeetingSettings()")
    cancel_guard = cancel.split("{", 1)[1].strip().splitlines()[0]
    assert cancel_guard == "if self.finishRestoredMeetingSettingsIfPending() { return }"
    save = declaration(source, "private func saveMeetingSettings()")
    save_guard = save.split("{", 1)[1].strip().splitlines()[0]
    assert save_guard == "guard SettingsStore.shared.fluidMeetEnabled, !self.finishRestoredMeetingSettingsIfPending() else { return false }"
    settings_editor = declaration(source, "private func settingsEditor(")
    editor_observer = declaration(settings_editor, ".onReceive(NotificationCenter.default.publisher(for: .settingsBackupDidRestore))")
    editor_restore = editor_observer.split("{ _ in", 1)[1].rsplit("}", 1)[0]

    draft = declaration(source, "struct MeetingTranscriptionSetupDraft:")
    if baseline is not None:
        assert draft == declaration(baseline, "struct MeetingTranscriptionSetupDraft:")
    members = "\n".join(declaration(source, marker) for marker in (
        "private var canRefreshSetupAfterBackupRestore:",
        "private func applyPendingBackupSetupRefresh()",
        "private func loadSavedSetup()",
        "private func finishRestoredMeetingSettingsIfPending()",
    ))
    detection_save = "\n".join(declaration(source, marker) for marker in (
        "if self.setupDraft.autoDetectEnabled != self.setupDraftBeforeEditing.autoDetectEnabled",
        "if self.setupDraft.browserDetectionEnabled != self.setupDraftBeforeEditing.browserDetectionEnabled",
    ))
    swift = r'''
import Foundation

enum MeetingCaptureMode { case onlineCall, inRoom, systemAudio }
typealias MeetingRecordingDefaults = Defaults
struct Defaults { var languageCode: String? = "en"; var mode: MeetingCaptureMode = .onlineCall; var isConfigured = false; var applicationBundleIdentifier: String?; var applicationDisplayName: String? }
final class SettingsStore {
    static let shared = SettingsStore()
    var meetingRecordingDefaults = Defaults()
    var meetingRecentApplication: Identity?
    var meetingAutoDetectEnabled = true
    var meetingAutoDetectBrowserEnabled = true
    var meetingAudioRetentionPolicy = 7
    var fluidMeetEnabled = true
}
typealias MeetingApplicationIdentity = Identity
struct Identity { let id: String; var bundleIdentifier: String { id }; var displayName: String { id } }
struct Option { let identity: Identity }
final class Coordinator { var isQuiescent = true; var activeLanguage = "en" }
''' + declaration((ROOT / 'Sources/Fluid/Services/Meeting/MeetingRecordingSource.swift').read_text(), 'nonisolated extension MeetingRecordingDefaults').replace('nonisolated ', '') + '\n' + draft + r'''
final class Harness {
    let coordinator = Coordinator()
    var setupDraft = MeetingTranscriptionSetupDraft()
    var setupDraftBeforeEditing = MeetingTranscriptionSetupDraft()
    var pendingBackupSetupRefresh = false
    var cachedSystemDefaultMicrophoneUID: String? = "cached-mic"
    var isStarting = false, isStopping = false, isRetrying = false
    var isRefreshingSources = false
    var actionErrorMessage: String?
    var microphones = [Option(identity: Identity(id: "cached-mic"))]
    var applications = [Option(identity: Identity(id: "cached-app"))]
    var draftMeetingAudioRetentionPolicy = 7
    var selectedIdentities = 0
    var persistedWrites = 0
    var hardwareQueries = 0
    func selectPreferredMicrophone(from identities: [Identity], systemDefaultUID: String?) {
        selectedIdentities += 1
        setupDraft.selectedMicrophoneID = identities.first(where: { $0.id == systemDefaultUID })?.id
    }
    func selectPreferredApplication(from identities: [Identity]) {
        selectedIdentities += 1
        setupDraft.selectedApplicationID = identities.first?.id
    }
    func regenerateDefaultTitleIfNeeded() {
        if !setupDraft.titleWasEdited {
            setupDraft.title = MeetingTranscriptionSetupDraft.defaultTitle(mode: setupDraft.mode, applicationDisplayName: nil)
        }
    }
''' + members + r'''
    func saveDetection() {
        let settings = SettingsStore.shared
''' + detection_save + r'''
    }
    func notifyRestore() { pendingBackupSetupRefresh = true; applyPendingBackupSetupRefresh() }
    func reachSafePoint() { if canRefreshSetupAfterBackupRestore { applyPendingBackupSetupRefresh() } }
    func notifyRestoreWhileEditing() {
''' + editor_restore + r'''
    }
    func saveSettings() -> Bool {
''' + save_guard + r'''
        persistedWrites += 1
        return true
    }
    func cancelSettings() {
''' + cancel_guard + r'''
        hardwareQueries += 1
    }
    func expect(_ ok: Bool, _ message: String) { check(ok, message) }
}
var assertions = 0
func check(_ ok: Bool, _ message: String) {
    assertions += 1
    if !ok { fatalError(message) }
}
func restored(_ language: String = "fr", _ mode: MeetingCaptureMode = .inRoom) {
    SettingsStore.shared.meetingRecordingDefaults = Defaults(languageCode: language, mode: mode)
}
func fresh() -> Harness {
    restored("en", .onlineCall)
    SettingsStore.shared.meetingAutoDetectEnabled = true
    SettingsStore.shared.meetingAutoDetectBrowserEnabled = true
    SettingsStore.shared.meetingAudioRetentionPolicy = 7
    SettingsStore.shared.fluidMeetEnabled = true
    return Harness()
}
@main enum Tests {
 static func main() {
    let stale = fresh()
    SettingsStore.shared.meetingAutoDetectEnabled = false
    SettingsStore.shared.meetingAutoDetectBrowserEnabled = false
    stale.saveDetection()
    check(!SettingsStore.shared.meetingAutoDetectEnabled && !SettingsStore.shared.meetingAutoDetectBrowserEnabled,
          "saving unchanged settings preserves newer detection choices")
    let edited = fresh()
    edited.setupDraft.autoDetectEnabled = false
    edited.setupDraft.browserDetectionEnabled = false
    edited.saveDetection()
    check(!SettingsStore.shared.meetingAutoDetectEnabled && !SettingsStore.shared.meetingAutoDetectBrowserEnabled,
          "explicit switch edits are saved")
    let mixed = fresh()
    mixed.setupDraft.autoDetectEnabled = false
    SettingsStore.shared.meetingAutoDetectBrowserEnabled = false
    mixed.saveDetection()
    check(!SettingsStore.shared.meetingAutoDetectEnabled && !SettingsStore.shared.meetingAutoDetectBrowserEnabled,
          "editing one switch does not overwrite a newer choice for the other")
    // Reproduce pre-fix: real production draft is a value snapshot, not a settings binding.
    let baseline = fresh()
    restored()
    check(baseline.setupDraft.languageCode == "en" && baseline.setupDraft.mode == .systemAudio,
          "baseline hidden page keeps stale language/mode after defaults import")
    print("PASS: setup draft is a snapshot; restore notification must refresh it")
    baseline.notifyRestore()
    check(baseline.setupDraft.languageCode == "fr" && baseline.setupDraft.mode == .systemAudio, "idle restore refreshes language/mode")
    check(baseline.setupDraftBeforeEditing == baseline.setupDraft, "cancel snapshot follows restored setup")
    check(baseline.hardwareQueries == 0 && baseline.persistedWrites == 0, "restore handler performs neither synchronous source queries nor persistence")
    check(baseline.setupDraft.selectedMicrophoneID == "cached-mic" && baseline.setupDraft.selectedApplicationID == "cached-app", "cached identities populate restored setup")
    check(baseline.coordinator.activeLanguage == "en", "active capture configuration is never rewritten")

    for blocker in 0..<5 {
        let h = fresh()
        switch blocker {
        case 0: h.coordinator.isQuiescent = false
        case 1: h.isStarting = true
        case 2: h.isStopping = true
        case 3: h.isRetrying = true
        default: h.isRefreshingSources = true
        }
        h.setupDraft.title = "User's meeting"; h.setupDraft.titleWasEdited = true
        restored(); h.notifyRestore()
        check(h.pendingBackupSetupRefresh && h.setupDraft.languageCode == "en", "busy workspace restore defers \(blocker)")
        check(h.selectedIdentities == 0 && h.persistedWrites == 0, "deferral has no effects \(blocker)")
        restored("de", .onlineCall); h.notifyRestore()
        check(h.setupDraft.title == "User's meeting", "repeated restore preserves active edited input \(blocker)")
        h.coordinator.isQuiescent = true; h.isStarting = false; h.isStopping = false
        h.isRetrying = false; h.isRefreshingSources = false
        h.reachSafePoint()
        check(!h.pendingBackupSetupRefresh && h.setupDraft.languageCode == "de", "workspace safe point uses latest coalesced restore \(blocker)")
        check(h.setupDraft.title == "User's meeting" && h.setupDraft.titleWasEdited, "custom title survives refresh \(blocker)")
        let identityCount = h.selectedIdentities
        h.reachSafePoint()
        check(h.selectedIdentities == identityCount, "safe-point events do not replay completed restore \(blocker)")
    }
    for save in [false, true] {
        let editor = fresh()
        restored(); editor.notifyRestoreWhileEditing()
        check(editor.pendingBackupSetupRefresh && editor.setupDraft.languageCode == "en", "editing defers replacing the draft")
        if save {
            check(!editor.saveSettings(), "stale Save leaves the restored draft open for review")
        } else {
            editor.cancelSettings()
        }
        check(!editor.pendingBackupSetupRefresh && editor.setupDraft.languageCode == "fr", "Save or Cancel loads restored settings")
        check(editor.persistedWrites == 0 && editor.hardwareQueries == 0, "stale Save or Cancel stops before writing or refreshing sources")
    }
    let workspace = fresh()
    let editor = fresh()
    workspace.coordinator.isQuiescent = false
    restored(); workspace.notifyRestore(); editor.notifyRestoreWhileEditing()
    check(!editor.saveSettings() && editor.setupDraft.languageCode == "fr", "settings can show the restored draft while capture is active")
    check(workspace.pendingBackupSetupRefresh && workspace.setupDraft.languageCode == "en", "the active workspace keeps its setup")
    workspace.coordinator.isQuiescent = true; workspace.reachSafePoint()
    check(workspace.setupDraft.languageCode == "fr" && workspace.persistedWrites == 0, "capture completion applies pending restore without writes")

    let disabledEditor = fresh()
    SettingsStore.shared.fluidMeetEnabled = false
    check(!disabledEditor.saveSettings() && disabledEditor.persistedWrites == 0, "a save from hidden settings cannot write after FluidMeet is turned off")

    let rapid = fresh()
    restored(); rapid.notifyRestore()
    restored("de", .onlineCall); rapid.notifyRestore()
    check(rapid.setupDraft.languageCode == "de" && rapid.setupDraft.mode == .systemAudio, "rapid change-back restore keeps latest values")
    restored("fr", .inRoom); rapid.notifyRestore(); restored("de", .inRoom); rapid.notifyRestore()
    check(rapid.setupDraft.languageCode == "de" && !rapid.pendingBackupSetupRefresh, "same-mode repeated restores consume latest language without stale pending state")
    let legacy = fresh(); SettingsStore.shared.meetingRecordingDefaults.languageCode = nil
    legacy.notifyRestore()
    check(legacy.setupDraft.languageCode == "en" && legacy.hardwareQueries == 0, "legacy language defaults to English without source discovery")
    let missing = fresh(); missing.microphones = []; missing.applications = []
    restored(); missing.notifyRestore()
    check(missing.setupDraft.selectedMicrophoneID == nil && missing.setupDraft.selectedApplicationID == nil, "missing cached sources stay unselected")
    check(missing.hardwareQueries == 0 && !missing.pendingBackupSetupRefresh, "missing sources do not create a permanent pending restore")
    print("PASS: \(assertions) production-handler assertions")
 }
}
'''
    with tempfile.TemporaryDirectory(prefix="fluidvoice-meeting-backup-") as directory:
        directory = Path(directory)
        swift_file = directory / "Tests.swift"
        swift_file.write_text(swift)
        executable = directory / "tests"
        subprocess.run(["xcrun", "swiftc", "-parse-as-library", str(swift_file), "-o", str(executable)],
                       env=env, check=True, timeout=60)
        subprocess.run([str(executable)], env=env, check=True, timeout=15)


if __name__ == "__main__":
    main()
