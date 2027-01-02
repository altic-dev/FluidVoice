import AVFoundation
import SwiftUI

/// Reuses the prompt-test sandbox: no provider selection, history, clipboard, or external typing writes.
struct FluidIntelligenceDemoView: View {
    @ObservedObject var asr: ASRService
    let onStart: () -> Void
    let onStop: () async -> Void
    let onCancel: () -> Void
    let onSetup: () -> Void
    let runExample: (String, String) async throws -> String
    @Environment(\.fluidPopupClose) private var dismiss
    @Environment(\.theme) private var theme
    @ObservedObject private var sandbox = DictationPromptTestCoordinator.shared
    @ObservedObject private var overlay = NotchContentState.shared
    @State private var selected = 0
    @State private var modelID: String?
    @State private var checking = true
    @State private var sessionID: UUID?
    @State private var sampleTask: Task<Void, Never>?
    @State private var runningSample = false
    @State private var stoppingVoice = false
    @State private var result = ""
    @State private var error = ""

    /// One thing Fluid Intelligence does: its name, what it does in a line, and a sample.
    private struct Example {
        let title: String
        let summary: String
        let spoken: String
        let expected: String
    }

    private static let examples: [Example] = [
        Example(
            title: "Corrections",
            summary: "Keeps the fix when you change your mind",
            spoken: "I'm free at 7:30 tomorrow morning. Would you be available for a quick call? Sorry, I meant 9:30 am.",
            expected: "I'm free at 9:30 am tomorrow morning. Would you be available for a quick call?"
        ),
        Example(title: "Lists", summary: "Turns spoken items into a list", spoken: "Grocery list. First one is apples, second one is milk, third one is egg.", expected: "Grocery list\n\n1. Apples\n2. Milk\n3. Egg"),
        Example(
            title: "Paragraphs",
            summary: "Splits long thoughts into paragraphs",
            spoken: "I think I'm gonna meet you tomorrow at 3 p.m. Let me know if the time works. If not, we can figure out some other time. Also, I think you need to fix the bug. Please let me know if you need some help there.",
            expected: "I think I'm gonna meet you tomorrow at 3 p.m. Let me know if the time works. If not, we can figure out some other time.\n\nAlso, I think you need to fix the bug. Please let me know if you need some help there."
        ),
        Example(
            title: "Repetitions",
            summary: "Drops repeats and filler words",
            spoken: "I think we should, we should review the plan tomorrow, um, before the meeting.",
            expected: "I think we should review the plan tomorrow before the meeting."
        ),
    ]

    private static let listWidth: CGFloat = 250

    private var busy: Bool {
        self.asr.isRunningOrStarting || self.overlay.isProcessing || self.sandbox.isProcessing || self.runningSample || self.stoppingVoice
    }

    private var canUseVoice: Bool {
        self.asr.isAsrReady && self.asr.micStatus == .authorized
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center) {
                Text("What Fluid Intelligence can do")
                    .fluidText(.sheetTitle)
                    .foregroundStyle(self.theme.look.text)
                Spacer(minLength: self.theme.metrics.spacing.md)
                FluidCloseButton { self.dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(self.busy)
            }
            .padding(.horizontal, self.theme.metrics.spacing.xl)
            .padding(.vertical, self.theme.metrics.spacing.md)
            FluidHairline()
            HStack(spacing: 0) {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Self.examples.indices, id: \.self) { index in
                            self.exampleRow(index)
                        }
                    }
                }
                .frame(width: Self.listWidth)
                FluidHairline(axis: .vertical)
                FluidScrollView {
                    self.detail
                        .id(self.selected)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(self.theme.metrics.spacing.xl)
                }
            }
            .frame(maxHeight: .infinity)
            FluidHairline()
            HStack(spacing: self.theme.metrics.spacing.sm) {
                Text(self.footerNote)
                    .fluidText(.label)
                    .foregroundStyle(self.theme.look.tertiaryText)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: self.theme.metrics.spacing.md)
                self.actions
            }
            .padding(.horizontal, self.theme.metrics.spacing.xl)
            .padding(.top, self.theme.metrics.spacing.md)
            .padding(.bottom, self.theme.metrics.spacing.lg)
        }
        .fluidOpensWithoutFocus()
        .tint(self.theme.look.text)
        .fluidPopupDismissDisabled(self.busy)
        .task {
            let model = PrivateAIIntegrationService.selectedModel
            let installed = await Task.detached(priority: .utility) { PrivateAIIntegrationService.isModelInstalled(model) }.value
            guard !Task.isCancelled else { return }
            self.modelID = installed ? PrivateAIProviderPromptFormat.verifiedModelID(for: model.id) : nil
            self.checking = false
        }
        .onChange(of: self.selected) { _, _ in self.result = ""; self.error = "" }
        .onChange(of: self.sandbox.lastOutputText) { _, text in
            guard self.sessionID == self.sandbox.sessionID else { return }
            self.result = text
        }
        .onChange(of: self.sandbox.lastError) { _, text in
            guard self.sessionID == self.sandbox.sessionID else { return }
            self.error = text
        }
        .onDisappear {
            self.sampleTask?.cancel()
            if self.sessionID == self.sandbox.sessionID {
                if self.asr.isRunningOrStarting { self.onCancel() }
                self.sandbox.deactivate()
            }
        }
    }

    private func exampleRow(_ index: Int) -> some View {
        let example = Self.examples[index]
        return Button { self.selected = index } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(example.title)
                    .fluidText(.rowTitle)
                    .foregroundStyle(self.theme.look.text)
                Text(example.summary)
                    .fluidText(.label)
                    .foregroundStyle(self.theme.look.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, self.theme.metrics.spacing.xl)
            .padding(.vertical, self.theme.metrics.spacing.md)
        }
        .fluidSelectableRow(isSelected: self.selected == index)
        .disabled(self.busy)
        .accessibilityAddTraits(self.selected == index ? .isSelected : [])
    }

    private var detail: some View {
        let example = Self.examples[self.selected]
        return VStack(alignment: .leading, spacing: self.theme.metrics.spacing.lg) {
            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
                Text("You say")
                    .fluidText(.label)
                    .foregroundStyle(self.theme.look.tertiaryText)
                Text("“\(example.spoken)”")
                    .fluidText(.body)
                    .foregroundStyle(self.theme.look.secondaryText)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(self.theme.metrics.spacing.lg)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(self.theme.look.quietFill, in: RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous))
            }
            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
                Text(self.result.isEmpty ? "Example result" : "Your result")
                    .fluidText(.label)
                    .foregroundStyle(self.theme.look.tertiaryText)
                FluidSurfaceCard(padding: self.theme.metrics.spacing.lg) {
                    Text(self.result.isEmpty ? example.expected : self.result)
                        .fluidText(.body)
                        .foregroundStyle(self.theme.look.text)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if !self.error.isEmpty {
                Label(self.error, systemImage: "exclamationmark.circle")
                    .fluidText(.body)
                    .foregroundStyle(self.theme.look.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// One line that answers what the user wonders right now: what is happening, or what is missing.
    private var footerNote: String {
        if self.asr.isRunning { return "Listening. Stop when you’re finished." }
        if self.busy { return "Writing your result…" }
        if self.checking { return "Checking for the model…" }
        if self.modelID == nil { return "Needs the Fluid Intelligence model on this Mac." }
        if !self.canUseVoice { return "Voice needs a speech model and microphone access." }
        return "Nothing is typed into other apps or saved."
    }

    @ViewBuilder
    private var actions: some View {
        if self.checking {
            ProgressView().controlSize(.small)
        } else if let modelID {
            Button("Run this example") { self.tryExample(modelID: modelID) }
                .fluidAction()
                .disabled(self.busy)
            Button(self.asr.isRunning ? "Stop and polish" : "Try with your voice", systemImage: self.asr.isRunning ? "stop.fill" : "mic") {
                if self.asr.isRunning {
                    self.stoppingVoice = true
                    Task {
                        await self.onStop()
                        self.stoppingVoice = false
                    }
                } else {
                    self.activateSandbox(modelID: modelID)
                    self.onStart()
                }
            }
            .fluidAction(.primary)
            .disabled(
                self.runningSample || self.stoppingVoice || self.overlay.isProcessing || self.sandbox.isProcessing || self.asr.isStarting || !self.canUseVoice
            )
        } else {
            Button("Set up Fluid Intelligence", action: self.onSetup).fluidAction(.primary)
        }
    }

    private func activateSandbox(modelID: String) {
        guard !self.sandbox.isActive || self.sessionID == self.sandbox.sessionID else { return }
        self.sandbox.activate(draftPromptText: "", providerID: PrivateAIProviderFeature.shared.providerID, model: modelID, usesBuiltInPrompt: true)
        self.sessionID = self.sandbox.sessionID
        self.result = ""
        self.error = ""
    }

    private func tryExample(modelID: String) {
        self.activateSandbox(modelID: modelID)
        guard self.sessionID == self.sandbox.sessionID else { return }
        self.runningSample = true
        self.sandbox.isProcessing = true
        let input = Self.examples[self.selected].spoken
        self.sampleTask = Task { @MainActor in
            defer {
                self.runningSample = false
                if self.sessionID == self.sandbox.sessionID { self.sandbox.isProcessing = false }
            }
            do {
                let output = try await self.runExample(input, modelID)
                try Task.checkCancellation()
                guard !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    self.error = "No text was returned. Try again."
                    return
                }
                self.result = output
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}
