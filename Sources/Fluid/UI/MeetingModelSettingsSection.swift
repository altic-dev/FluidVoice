import SwiftUI

struct MeetingModelSettingsSection: View {
    let onModelImported: @MainActor () -> Void
    @Environment(\.theme) private var theme
    @ObservedObject private var store = MeetingDiarizationModelStore.shared

    var body: some View {
        FluidManagementGroup(title: "Speaker labels") {
            HStack(spacing: self.theme.metrics.spacing.lg) {
                VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xs) {
                    Text("Identify each speaker")
                        .fluidText(.rowTitle)
                        .foregroundStyle(self.theme.look.text)
                    self.status
                    Text(self.details)
                        .fluidText(.label)
                        .foregroundStyle(self.theme.look.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: self.theme.metrics.spacing.md)
                if case .failed = self.store.state {
                    Button("Try again") { self.store.prepareInBackground() }
                        .fluidAction()
                        .disabled(!CPUArchitecture.isAppleSilicon)
                }
            }
        }
        .task { self.store.prepareInBackground() }
        .onChange(of: self.store.state) { _, state in
            if case .ready = state { self.onModelImported() }
        }
    }

    private var details: String {
        guard CPUArchitecture.isAppleSilicon else {
            return "FluidMeet recording currently requires an Apple silicon Mac."
        }
        if case let .ready(installed) = self.store.state {
            let size = ByteCountFormatter.string(fromByteCount: installed.totalByteCount, countStyle: .file)
            return "Nemotron 3 Diarization · \(size) · stays on this Mac"
        }
        return "Downloads once (about 200 MB) and stays on this Mac. Recording works while it downloads; transcription waits for it."
    }

    @ViewBuilder private var status: some View {
        switch self.store.state {
        case .idle, .checking:
            HStack(spacing: self.theme.metrics.spacing.sm) {
                ProgressView().controlSize(.small)
                Text("Checking model…")
                    .fluidText(.label)
                    .foregroundStyle(self.theme.look.secondaryText)
            }
        case let .downloading(fraction):
            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xs) {
                FluidProgressBar(fraction: fraction)
                    .frame(maxWidth: 220)
                Text(fraction < 1 ? "Downloading · \(Int(fraction * 100))%" : "Installing…")
                    .fluidText(.label)
                    .foregroundStyle(self.theme.look.secondaryText)
                    .fluidMonospacedDigit()
            }
        case .ready:
            Label("Ready · runs after recording", systemImage: "checkmark.circle.fill")
                .fluidText(.label)
                .foregroundStyle(self.theme.look.secondaryText)
        case let .failed(message):
            FluidWarningLabel(message)
        }
    }
}
