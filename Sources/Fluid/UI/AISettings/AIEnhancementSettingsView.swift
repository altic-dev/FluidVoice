import SwiftUI

struct AIEnhancementSettingsView: View {
    enum Content {
        case cleanupManagement
        case cloudProviders
        case cleanupStyles
        case editMode
    }

    let content: Content
    @ObservedObject var viewModel: AIEnhancementSettingsViewModel
    @ObservedObject var privateAIController: PrivateAISettingsController
    @ObservedObject var settings: SettingsStore
    @ObservedObject var promptTest: DictationPromptTestCoordinator
    let theme: AppTheme
    @Binding var activeShortcutRecordingTarget: ShortcutRecordingTarget?
    @Binding var shortcutRecordingMessage: String?
    @State var expandedProviderID: String? = nil
    @State var showingAddProviderSheet = false
    @State var showingPromptProviderSetup = false
    @State var managedExternalProviderID: String?
    @State var showingRemoveProviderConfirmation = false
    @State var providerSearchText: String = ""
    @State var showsAppSpecificStyles = false
    @State var showsAdvancedCleanup = false
    @FocusState var isPromptNameFocused: Bool
    @State var promptEditorPrimarySelectionDraft: SettingsStore.DictationPromptSelection? = nil
    @State var promptEditorShortcutDraft: HotkeyShortcut? = nil
    @State var promptEditorProviderIDDraft: String = ""
    @State var promptEditorModelDraft: String = ""
    @State var promptEditorOriginalConfiguration: SettingsStore.DictationPromptConfiguration? = nil

    var body: some View {
        self.configurationContent
            .onAppear {
                self.viewModel.onAppear()
            }
            .onChange(of: self.viewModel.connectionStatus) { oldValue, newValue in
                if oldValue == .success && newValue != .success {
                    self.expandedProviderID = self.viewModel.selectedProviderID
                }
            }
            .onChange(of: self.viewModel.showKeychainPermissionAlert) { _, isPresented in
                guard isPresented else { return }
                self.viewModel.presentKeychainAccessAlert(message: self.viewModel.keychainPermissionMessage)
                self.viewModel.showKeychainPermissionAlert = false
            }
            .alert("Delete style?", isPresented: self.$viewModel.showingDeletePromptConfirm) {
                Button("Delete", role: .destructive) {
                    self.viewModel.deletePendingPrompt()
                }
                Button("Cancel", role: .cancel) {
                    self.viewModel.clearPendingDeletePrompt()
                }
            } message: {
                if self.viewModel.pendingDeletePromptName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("This cannot be undone.")
                } else {
                    Text("“\(self.viewModel.pendingDeletePromptName)” will be deleted. This cannot be undone.")
                }
            }
            .alert(
                "Couldn't Add App Override",
                isPresented: Binding(
                    get: { !self.viewModel.appPromptBindingErrorMessage.isEmpty },
                    set: { isPresented in
                        if !isPresented {
                            self.viewModel.appPromptBindingErrorMessage = ""
                        }
                    }
                )
            ) {
                Button("OK", role: .cancel) {
                    self.viewModel.appPromptBindingErrorMessage = ""
                }
            } message: {
                Text(self.viewModel.appPromptBindingErrorMessage)
            }
    }

    @ViewBuilder
    private var configurationContent: some View {
        switch self.content {
        case .cleanupManagement:
            self.cleanupManagementContent
        case .cloudProviders:
            if PrivateAIProviderFeature.shared.isAvailable {
                self.addedExternalProvidersSection(title: "Cloud AI Providers")
            } else {
                self.providerConfigurationContent
            }
        case .cleanupStyles:
            self.advancedSettingsCard
        case .editMode:
            self.editModeSection
        }
    }
}
