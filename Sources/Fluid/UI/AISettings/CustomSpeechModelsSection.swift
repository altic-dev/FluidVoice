import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings → Voice Engine section listing user-added GGUF models.
struct CustomSpeechModelsSection: View {
    @ObservedObject var controller: CustomSpeechModelsController
    @ObservedObject var settings: SettingsStore
    let theme: AppTheme
    let titleColor: Color
    let secondaryColor: Color
    /// Same guard that disables the built-in engine actions (dictation, downloads, preparation).
    let isActionBlocked: Bool

    @State private var isEnteringLink = false
    @State private var linkText = ""
    @State private var pendingRemoval: CustomSpeechModel?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Custom Models")
                    .font(self.theme.typography.sectionTitle)
                    .foregroundStyle(self.titleColor)
                Spacer()
                Menu {
                    Button("Choose GGUF file…") { self.chooseFile { url in await self.controller.addLocalFile(url) } }
                    Button("Download from Hugging Face…") { self.isEnteringLink = true }
                } label: {
                    Label("Add model", systemImage: "plus")
                }
                .fluidDropdownStyle()
                .disabled(self.controller.isBusy)
            }
            Text("Any GGUF speech model transcribe.cpp can run, for example a Turkish Parakeet. Models with word timings also work in meetings.")
                .font(self.theme.typography.bodySmall)
                .foregroundStyle(self.secondaryColor)
                .fixedSize(horizontal: false, vertical: true)

            if self.isEnteringLink {
                self.linkEntry
            }
            self.operationStatus

            VStack(spacing: 8) {
                ForEach(self.controller.models) { model in
                    self.row(for: model)
                }
            }
        }
        .confirmationDialog(
            "Remove “\(self.pendingRemoval?.displayName ?? "")”?",
            isPresented: Binding(get: { self.pendingRemoval != nil }, set: { if !$0 { self.pendingRemoval = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) {
                if let model = self.pendingRemoval { self.controller.remove(model.id) }
                self.pendingRemoval = nil
            }
        } message: {
            Text("The model file is deleted from this Mac.")
        }
    }

    private var linkEntry: some View {
        HStack(spacing: 8) {
            TextField("owner/repo or a huggingface.co link to a .gguf file", text: self.$linkText)
                .textFieldStyle(.roundedBorder)
                .onSubmit(self.submitLink)
                .accessibilityLabel("Hugging Face repository or file link")
            Button("Download", action: self.submitLink)
                .fluidGlassAction(prominent: true)
                .disabled(self.linkText.trimmingCharacters(in: .whitespaces).isEmpty || self.controller.isBusy)
            Button("Cancel") {
                self.isEnteringLink = false
                self.linkText = ""
            }
            .fluidGlassAction(quiet: true)
        }
    }

    @ViewBuilder private var operationStatus: some View {
        switch self.controller.operation {
        case .idle:
            EmptyView()
        case .importing:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Reading model…").font(self.theme.typography.bodySmall).foregroundStyle(self.secondaryColor)
            }
        case let .downloading(fraction):
            HStack(spacing: 8) {
                ProgressView(value: fraction).frame(maxWidth: 220)
                Text("Downloading · \(Int(fraction * 100))%")
                    .font(self.theme.typography.bodySmall)
                    .foregroundStyle(self.secondaryColor)
                    .monospacedDigit()
                Button("Cancel") { self.controller.cancel() }.fluidGlassAction(quiet: true)
            }
        case let .choosingFile(repo, _, files, license):
            VStack(alignment: .leading, spacing: 6) {
                Text("\(repo) has several model files. Choose one\(license.map { " · License: \($0)" } ?? "").")
                    .font(self.theme.typography.bodySmall)
                    .foregroundStyle(self.secondaryColor)
                ForEach(files, id: \.self) { file in
                    Button {
                        Task { await self.controller.download(path: file.path) }
                    } label: {
                        Text(file.byteCount.map { "\(file.path) · \(ByteCountFormatter.string(fromByteCount: $0, countStyle: .file))" } ?? file.path)
                    }
                    .fluidGlassAction(quiet: true)
                }
                Button("Cancel") { self.controller.cancel() }.fluidGlassAction(quiet: true)
            }
        case let .failed(message):
            HStack(spacing: 8) {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(self.theme.typography.bodySmall)
                    .foregroundStyle(self.theme.palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Dismiss") { self.controller.dismissError() }.fluidGlassAction(quiet: true)
            }
        }
    }

    private func row(for model: CustomSpeechModel) -> some View {
        let status = self.controller.fileStatus(model)
        let isActive = self.controller.isActive(model)
        return HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(model.displayName)
                        .font(self.theme.typography.bodyStrong)
                        .foregroundStyle(self.titleColor)
                    if isActive {
                        Text("Active")
                            .font(self.theme.typography.captionStrong)
                            .foregroundStyle(self.theme.palette.success)
                    }
                }
                Text(self.detailLine(for: model))
                    .font(self.theme.typography.bodySmall)
                    .foregroundStyle(self.secondaryColor)
                Text(model.providesWordTimings ? "Word timings · works in meetings" : "No word timings · meetings use Parakeet")
                    .font(self.theme.typography.bodySmall)
                    .foregroundStyle(self.secondaryColor)
                if status != .present {
                    Label(status == .missing ? "File missing" : "File damaged", systemImage: "exclamationmark.triangle")
                        .font(self.theme.typography.bodySmall)
                        .foregroundStyle(self.theme.palette.warning)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                if status == .present {
                    if !isActive {
                        Button("Use") { self.controller.use(model.id) }
                            .fluidGlassAction(prominent: true)
                    }
                } else {
                    if model.sourceURL != nil {
                        Button("Re-download") { Task { await self.controller.redownload(model.id) } }
                            .fluidGlassAction()
                    }
                    Button("Choose file…") {
                        self.chooseFile { url in await self.controller.restoreFromFile(model.id, url: url) }
                    }
                    .fluidGlassAction()
                }
                Button("Remove") { self.pendingRemoval = model }
                    .fluidGlassAction(quiet: true)
            }
            .disabled(self.controller.isBusy || self.isActionBlocked)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(self.theme.palette.contentBackground.opacity(isActive ? 0.9 : 0.5))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(isActive ? self.theme.palette.accent.opacity(0.6) : self.theme.palette.cardBorder.opacity(0.3), lineWidth: 1)
                )
        )
        .accessibilityElement(children: .contain)
    }

    private func detailLine(for model: CustomSpeechModel) -> String {
        let languages = model.languageCodes.isEmpty
            ? "Any language"
            : model.languageCodes.map { VoiceEngineLanguageCatalog.displayName(forLanguageID: $0) }.joined(separator: ", ")
        var parts = [languages, model.architecture, ByteCountFormatter.string(fromByteCount: model.byteCount, countStyle: .file)]
        if let license = model.license { parts.append("License: \(license)") }
        return parts.joined(separator: " · ")
    }

    private func submitLink() {
        let input = self.linkText
        guard !input.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        self.isEnteringLink = false
        self.linkText = ""
        Task { await self.controller.resolveHuggingFaceInput(input) }
    }

    private func chooseFile(_ handle: @escaping @MainActor (URL) async -> Void) {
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
}
