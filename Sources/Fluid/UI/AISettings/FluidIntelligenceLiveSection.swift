import SwiftUI

/// Retains controller ownership; card inspection never selects or loads a model.
struct FluidIntelligenceLiveSection<Management: View>: View {
    @Environment(\.theme) private var theme
    @ObservedObject var controller: PrivateAISettingsController
    let backendID: String
    let isPrimary: Bool
    let isVerified: Bool
    let makePrimary: () -> Void
    @ViewBuilder let management: () -> Management
    @State private var pendingDeletion: PrivateAIRegisteredModel?
    @State private var showsDeleteConfirmation = false
    @State private var showsVerificationResult = false
    @State private var verificationError: String?
    @State private var verifiedModelName = ""
    @State private var snapshots: [String: PrivateAIModelFiles] = [:]

    private struct ReadIdentity: Equatable {
        let selectedID: String
        let backendID: String
        let busy: Bool
    }

    private var models: [PrivateAIRegisteredModel] {
        PrivateAIModelRegistry.modelIDs().compactMap { PrivateAIModelRegistry.model(id: $0) }
    }

    private var readIdentity: ReadIdentity {
        ReadIdentity(selectedID: self.controller.privateAISelectedModelID, backendID: self.backendID, busy: self.controller.isBusy)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.lg) {
            FluidManagementRow(title: "Use for dictation", detail: "Use Fluid Intelligence as your default cleanup provider.") {
                ProviderDefaultButton(isCurrent: self.isPrimary, isEnabled: self.isVerified && !self.controller.isBusy, usesFlatStyle: true, action: self.makePrimary)
            }
            self.management()
            FluidManagementGroup(title: "Models") {
                ForEach(self.models) { model in
                    HStack(spacing: self.theme.metrics.spacing.md) {
                        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xs) {
                            Text(model.displayName).fluidText(.rowTitle)
                            if PrivateAIIntegrationService.readsDictationContext(model: model.id) {
                                ScreenContextChip(settings: .shared)
                            }
                        }
                        Spacer(minLength: self.theme.metrics.spacing.sm)
                        self.cardControls(model)
                    }
                }
            }
            FluidManagementGroup(title: "Storage") {
                FluidManagementRow(title: "Downloaded models") {
                    Button("Open models folder", systemImage: "folder", action: self.controller.revealPrivateAIModelFolder)
                        .fluidAction()
                }
            }
        }
        .task(id: self.readIdentity) {
            self.snapshots = [:]
            guard !self.controller.isBusy else { return }
            let identity = self.readIdentity
            let models = self.models
            let files = await PrivateAISettingsController.readModelFiles(models)
            guard !Task.isCancelled, identity == self.readIdentity else { return }
            self.snapshots = files
            for model in models {
                self.controller.refreshPrivateAIModelUpdateStatus(model)
            }
        }
        .alert("Delete downloaded model?", isPresented: self.$showsDeleteConfirmation, presenting: self.pendingDeletion) { model in
            Button("Cancel", role: .cancel) { self.pendingDeletion = nil }
            Button("Delete model", role: .destructive) {
                self.controller.deletePrivateAIModel(model)
                self.pendingDeletion = nil
            }
        } message: { model in
            Text("This removes \(model.displayName) from your Mac. You’ll need to download it again to use it. Your dictation history and shortcut settings won’t change.")
        }
        .alert(self.verificationError == nil ? "Model verified" : "Verification failed", isPresented: self.$showsVerificationResult) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(self.verificationError ?? "\(self.verifiedModelName) is ready to use on your Mac.")
        }
    }

    private func cardControls(_ model: PrivateAIRegisteredModel) -> some View {
        let files = self.snapshots[model.id]
        let needsDownload = self.controller.privateAILoadState.needsDownload(model.id)
        let active = self.controller.isActive(model, installed: files?.installed == true)
        let realUpdate = files?.installed == true && self.controller.privateAIModelUpdateStatusByID[model.id]?.state == .updateAvailable
        return VStack(alignment: .leading, spacing: 8) {
            if self.controller.privateAILoadState.isDownloading(model.id) {
                Text(PrivateAIModelDownloadProgressText.detailText(for: self.controller.privateAILoadState.downloadProgress(for: model.id)))
                    .font(self.theme.typography.caption).lineLimit(2)
            } else if self.controller.privateAILoadState.isLoading(model.id) {
                Text("Preparing model…").font(self.theme.typography.caption)
            } else if needsDownload {
                Text("Model files are missing. Download again to repair.")
                    .font(self.theme.typography.caption)
                    .foregroundStyle(self.theme.palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let failure = self.controller.privateAILoadState.failureMessage(for: model.id) {
                Text(failure).font(self.theme.typography.caption).foregroundStyle(.red).lineLimit(2).help(failure)
            }
            HStack(spacing: 8) {
                if active {
                    Text("Active").fluidText(.label).foregroundStyle(self.theme.look.secondaryText)
                        .accessibilityLabel("Active model")
                } else {
                    VStack(spacing: 4) {
                        Button {
                            guard let files else { return }
                            self.controller.previewModel(model.id)
                            self.controller.usePreviewModel(isInstalled: files.installed && !needsDownload, onReady: {})
                        } label: {
                            Text(needsDownload ? "Download again" : files?.installed == false ? "Download" : "Activate")
                                .font(self.theme.typography.bodyStrong)
                                .frame(minWidth: 76, minHeight: 24)
                        }
                        .fluidAction()
                        .disabled(self.controller.isBusy || files == nil || ((needsDownload || files?.installed == false) && !model.canDownload))
                        if files?.installed == false, let bytes = model.artifact.byteCount, bytes > 0 {
                            Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                                .font(self.theme.typography.caption)
                                .foregroundStyle(self.theme.palette.secondaryText)
                                .accessibilityLabel("Download size: \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))")
                        }
                    }
                }
                Menu {
                    if realUpdate {
                        Button("Update model") {
                            self.controller.updatePrivateAIModel(model)
                        }
                        .disabled(self.controller.isBusy)
                    }
                    Button("Verify model") {
                        self.controller.verifyPrivateAIConnection(model, onCompletion: { error in
                            self.verifiedModelName = model.displayName.replacingOccurrences(of: "Fluid-1", with: "Fluid 1")
                            self.verificationError = error
                            self.showsVerificationResult = true
                        })
                    }
                    .disabled(files?.installed != true || needsDownload || self.controller.isBusy)
                    Button("Deactivate model") {
                        self.controller.deactivateSelectedModel()
                    }
                    .disabled(!active || self.controller.isBusy)
                    Divider()
                    Button("Delete model…", role: .destructive) {
                        self.pendingDeletion = model
                        self.showsDeleteConfirmation = true
                    }
                    .disabled(files?.removable != true || self.controller.isBusy)
                } label: {
                    Text("Options")
                }
                .menuStyle(.button).fluidAction()
                .accessibilityLabel("Options for \(model.displayName)")
            }
        }
    }
}
