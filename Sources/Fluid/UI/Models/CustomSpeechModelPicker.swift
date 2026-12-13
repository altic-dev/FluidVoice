import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// User-added GGUF models in the speech model pop-up: the list part, shown under the built-in models.
/// Each part observes the controller itself, because the pop-up only observes the view model.
struct CustomSpeechModelPickerList: View {
    @Environment(\.theme) private var theme
    @ObservedObject var controller: CustomSpeechModelsController
    let columns: ModelPickerColumns
    @Binding var selection: UUID?

    @State private var isEnteringLink = false
    @State private var linkText = ""
    @FocusState private var linkFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: self.theme.metrics.spacing.sm) {
                Text("Custom models")
                    .fluidText(.label)
                    .foregroundStyle(self.theme.look.tertiaryText)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Menu {
                    Button("Choose GGUF file…") { chooseGGUFFile { url in await self.controller.addLocalFile(url) } }
                    Button("Download from Hugging Face…") {
                        self.isEnteringLink = true
                        self.linkFocused = true
                    }
                } label: {
                    Label("Add", systemImage: "plus")
                }
                .fluidDropdownStyle(appearance: .text)
                .fixedSize()
                .disabled(self.controller.isBusy)
            }
            .padding(.horizontal, self.theme.metrics.spacing.lg)
            .padding(.top, self.theme.metrics.spacing.lg)
            .padding(.bottom, self.theme.metrics.spacing.xs + 2)
            .overlay(alignment: .top) { FluidHairline() }

            if self.isEnteringLink || self.controller.operation != .idle {
                VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
                    if self.isEnteringLink { self.linkEntry }
                    CustomSpeechModelOperationStatus(controller: self.controller)
                }
                .padding(.horizontal, self.theme.metrics.spacing.lg)
                .padding(.bottom, self.theme.metrics.spacing.sm)
            }

            if self.controller.models.isEmpty {
                Text("Any GGUF speech model transcribe.cpp can run, for example a Turkish Parakeet.")
                    .fluidText(.label)
                    .foregroundStyle(self.theme.look.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, self.theme.metrics.spacing.lg)
                    .padding(.bottom, self.theme.metrics.spacing.md)
            }
            ForEach(Array(self.controller.models.enumerated()), id: \.element.id) { index, model in
                ModelPickerRowView(
                    row: self.row(for: model),
                    columns: self.columns,
                    best: (nil, nil),
                    isSelected: self.selection == model.id,
                    isFirst: index == 0
                ) {
                    self.selection = model.id
                }
            }
        }
    }

    private func row(for model: CustomSpeechModel) -> ModelPickerRow {
        let status = self.controller.fileStatus(model)
        return ModelPickerRow(
            id: model.id.uuidString,
            name: model.displayName,
            logo: .speech(.customGGUF),
            firstValue: nil,
            secondValue: nil,
            badge: status == .present ? nil : (status == .missing ? "File missing" : "File damaged"),
            isInUse: self.controller.isActive(model),
            tag: nil
        )
    }

    private var linkEntry: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
            TextField("owner/repo or a huggingface.co .gguf link", text: self.$linkText)
                .textFieldStyle(.plain)
                .fluidFieldChrome(isFocused: self.linkFocused)
                .fluidText(.body)
                .focused(self.$linkFocused)
                .onSubmit(self.submitLink)
                .accessibilityLabel("Hugging Face repository or file link")
            HStack(spacing: self.theme.metrics.spacing.sm) {
                Spacer(minLength: 0)
                Button("Cancel") {
                    self.isEnteringLink = false
                    self.linkText = ""
                }
                .fluidAction()
                Button("Download", action: self.submitLink)
                    .fluidAction(.primary)
                    .disabled(self.linkText.trimmingCharacters(in: .whitespaces).isEmpty || self.controller.isBusy)
            }
        }
    }

    private func submitLink() {
        let input = self.linkText
        guard !input.trimmingCharacters(in: .whitespaces).isEmpty, !self.controller.isBusy else { return }
        self.isEnteringLink = false
        self.linkText = ""
        Task { await self.controller.resolveHuggingFaceInput(input) }
    }
}

/// Progress, the file choice for a repository with several GGUF files, and errors of the last add.
private struct CustomSpeechModelOperationStatus: View {
    @Environment(\.theme) private var theme
    @ObservedObject var controller: CustomSpeechModelsController

    var body: some View {
        switch self.controller.operation {
        case .idle:
            EmptyView()
        case .importing:
            HStack(spacing: self.theme.metrics.spacing.sm) {
                ProgressView().controlSize(.small)
                Text("Reading model…").fluidText(.label).foregroundStyle(self.theme.look.secondaryText)
            }
        case let .downloading(fraction):
            HStack(spacing: self.theme.metrics.spacing.sm) {
                ProgressView(value: fraction).tint(self.theme.look.data)
                Text("\(Int(fraction * 100))%")
                    .fluidText(.label)
                    .foregroundStyle(self.theme.look.secondaryText)
                    .fluidMonospacedDigit()
                Button("Cancel") { self.controller.cancel() }.fluidAction()
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Downloading model, \(Int(fraction * 100)) percent")
        case let .choosingFile(repo, _, files, license):
            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xs) {
                Text("\(repo) has several model files. Choose one\(license.map { " · License: \($0)" } ?? "").")
                    .fluidText(.label)
                    .foregroundStyle(self.theme.look.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(files, id: \.self) { file in
                    Button {
                        Task { await self.controller.download(path: file.path) }
                    } label: {
                        Text(file.byteCount.map { "\(file.path) · \(ByteCountFormatter.string(fromByteCount: $0, countStyle: .file))" } ?? file.path)
                            .fluidText(.label)
                            .foregroundStyle(self.theme.look.text)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, self.theme.metrics.spacing.xs)
                    }
                    .fluidSelectableRow(isSelected: false, cornerRadius: self.theme.metrics.corners.sm)
                }
                HStack {
                    Spacer(minLength: 0)
                    Button("Cancel") { self.controller.cancel() }.fluidAction()
                }
            }
        case let .failed(message):
            HStack(alignment: .firstTextBaseline, spacing: self.theme.metrics.spacing.sm) {
                Label(message, systemImage: "exclamationmark.triangle")
                    .fluidText(.label)
                    .foregroundStyle(self.theme.look.text)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Dismiss") { self.controller.dismissError() }.fluidAction()
            }
        }
    }
}

/// Detail panel for a selected custom model.
struct CustomSpeechModelPickerDetail: View {
    @Environment(\.theme) private var theme
    @ObservedObject var controller: CustomSpeechModelsController
    let model: CustomSpeechModel
    /// Same guard that disables the built-in engine actions (dictation, downloads, preparation).
    let isActionBlocked: Bool

    @State private var confirmingRemoval = false

    var body: some View {
        let status = self.controller.fileStatus(self.model)
        // One stack so the removal alert attaches once, not to every row.
        VStack(alignment: .leading, spacing: 0) {
            ModelPickerDetailHeader(
                title: self.model.displayName,
                logo: .speech(.customGGUF),
                summary: "A GGUF speech model you added. It runs on this Mac with transcribe.cpp."
            )
            FluidFactRow(label: "Dictation language", value: self.languages)
            FluidFactRow(label: "Engine", value: self.model.architecture)
            FluidFactRow(label: "Meetings", value: self.model.providesWordTimings ? "Yes, it gives word timings" : "No, meetings use Parakeet")
            FluidFactRow(label: "Size", value: ByteCountFormatter.string(fromByteCount: self.model.byteCount, countStyle: .file))
            if let license = self.model.license {
                FluidFactRow(label: "License", value: license)
            }
            FluidFactRow(label: status == .present ? "Model file" : (status == .missing ? "File missing" : "File damaged")) {
                if status != .present {
                    if self.model.sourceURL != nil {
                        Button("Re-download") { Task { await self.controller.redownload(self.model.id) } }.fluidAction()
                    }
                    Button("Choose file…") {
                        chooseGGUFFile { url in await self.controller.restoreFromFile(self.model.id, url: url) }
                    }
                    .fluidAction()
                }
                Button("Remove…") { self.confirmingRemoval = true }.fluidAction()
            }
            .disabled(self.controller.isBusy || self.isActionBlocked)
            if let source = self.model.sourceURL {
                Link("Model source", destination: source).fluidAction()
            }
        }
        .alert("Remove custom model?", isPresented: self.$confirmingRemoval) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { self.controller.remove(self.model.id) }
        } message: {
            Text("This deletes \(self.model.displayName) from this Mac.")
        }
    }

    private var languages: String {
        self.model.languageCodes.isEmpty
            ? "Detected automatically"
            : self.model.languageCodes.map { VoiceEngineLanguageCatalog.displayName(forLanguageID: $0) }.joined(separator: ", ")
    }
}

/// Footer for a selected custom model, matching the built-in model footer: "Done" only once the
/// model is loaded, so a model that failed to load can be loaded again.
struct CustomSpeechModelPickerFooter: View {
    @Environment(\.theme) private var theme
    @ObservedObject var viewModel: VoiceEngineSettingsViewModel
    @ObservedObject var controller: CustomSpeechModelsController
    let model: CustomSpeechModel
    let close: () -> Void

    private var isActionBlocked: Bool {
        self.viewModel.areSpeechModelActionsBlocked
    }

    var body: some View {
        let isActive = self.controller.isActive(self.model)
        if isActive && self.viewModel.isPreparingSelectedModel {
            Text(self.viewModel.asr.modelPreparationStatusText).fluidText(.label)
            Spacer()
            Button("Cancel preparation", action: self.viewModel.cancelActiveModelPreparation)
                .fluidAction(size: .large)
                .disabled(self.viewModel.asr.isCancellingModelPreparation)
        } else if isActive && self.viewModel.asr.isAsrReady {
            Spacer(minLength: 0)
            Button("Done", action: self.close)
                .fluidAction(.primary, size: .large)
                .keyboardShortcut(.cancelAction)
        } else {
            let isPresent = self.controller.fileStatus(self.model) == .present
            if self.isActionBlocked || !isPresent {
                Text(isPresent ? "Another model is busy. Try again in a moment." : "Restore the model file to use it.")
                    .fluidText(.label)
                    .foregroundStyle(self.theme.look.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button("Cancel", action: self.close)
                .fluidAction(size: .large)
                .keyboardShortcut(.cancelAction)
            Button(isActive ? "Load again" : "Use this model") {
                self.controller.use(self.model.id)
                self.close()
            }
            .fluidAction(.primary, size: .large)
            .keyboardShortcut(.defaultAction)
            .disabled(self.isActionBlocked || self.controller.isBusy || !isPresent)
        }
    }
}

@MainActor
private func chooseGGUFFile(_ handle: @escaping @MainActor (URL) async -> Void) {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = false
    if let gguf = UTType(filenameExtension: "gguf") {
        panel.allowedContentTypes = [gguf]
    }
    panel.message = "Choose a GGUF speech model"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    Task { await handle(url) }
}
