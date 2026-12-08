import AppKit
import AVFoundation
import SwiftUI

/// Switches the microphone and the captured app while a meeting is recording.
struct MeetingSourceMenu<MenuLabel: View>: View {
    let session: MeetingSession
    let onSwitchMicrophone: (MeetingMicrophoneIdentity) -> Void
    let onSwitchApplication: (MeetingApplicationIdentity?) -> Void
    @ViewBuilder let label: () -> MenuLabel

    @State private var microphones: [MeetingMicrophoneIdentity] = []
    @State private var applications: [MeetingApplicationIdentity] = []

    var body: some View {
        Menu {
            Section(self.session.mode.capturesComputerAudio ? "Microphone (macOS default)" : "Microphone") {
                ForEach(self.microphones, id: \.captureDeviceID) { microphone in
                    Toggle(microphone.displayName, isOn: Binding(
                        get: { microphone.coreAudioUID == self.session.selectedMicrophone.coreAudioUID },
                        set: { if $0 { self.onSwitchMicrophone(microphone) } }
                    ))
                }
            }
            if self.session.mode.capturesComputerAudio {
                Section("Meeting audio") {
                    Toggle("All computer audio", isOn: Binding(
                        get: { self.session.capturedApplication == nil },
                        set: { if $0 { self.onSwitchApplication(nil) } }
                    ))
                    ForEach(self.applications, id: \.bundleIdentifier) { application in
                        Toggle(application.displayName, isOn: Binding(
                            get: { application.bundleIdentifier == self.session.capturedApplication?.bundleIdentifier },
                            set: { if $0 { self.onSwitchApplication(application) } }
                        ))
                    }
                }
            }
        } label: {
            self.label()
        }
        .task { await self.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasConnectedNotification)) { _ in
            Task { await self.refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification)) { _ in
            Task { await self.refresh() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            Task { await self.refresh() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            Task { await self.refresh() }
        }
    }

    private func refresh() async {
        self.microphones = await MeetingCaptureSourceCatalog.availableMicrophones()
        guard self.session.mode.capturesComputerAudio,
              let running = try? await MeetingCaptureSourceCatalog.availableApplications()
        else { return }
        // Only apps with a Dock presence; helpers and agents would bury the call apps.
        let visible = Set(NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap(\.bundleIdentifier))
        self.applications = MeetingRecordingSourceResolver.applicationChoices(from: running)
            .filter { visible.contains($0.bundleIdentifier) }
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }
}
