import SwiftUI

struct VoiceEngineSettingsScreen: View {
    let appServices: AppServices
    let theme: AppTheme

    @StateObject private var viewModel: VoiceEngineSettingsViewModel

    init(appServices: AppServices, theme: AppTheme) {
        self.appServices = appServices
        self.theme = theme
        _viewModel = StateObject(wrappedValue: VoiceEngineSettingsViewModel(
            settings: SettingsStore.shared,
            appServices: appServices
        ))
    }

    var body: some View {
        VoiceEngineSettingsView(
            viewModel: self.viewModel,
            settings: self.viewModel.settings,
            theme: self.theme
        )
        .fluidPageContent()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct AIEnhancementSettingsScreen: View {
    let menuBarManager: MenuBarManager
    let theme: AppTheme
    @StateObject private var viewModel: AIEnhancementSettingsViewModel
    @StateObject private var privateAIController: PrivateAISettingsController

    init(menuBarManager: MenuBarManager, theme: AppTheme) {
        self.menuBarManager = menuBarManager
        self.theme = theme

        let enhancementModel = AIEnhancementSettingsViewModel(
            settings: SettingsStore.shared,
            menuBarManager: menuBarManager,
            promptTest: DictationPromptTestCoordinator.shared
        )
        _viewModel = StateObject(wrappedValue: enhancementModel)
        _privateAIController = StateObject(wrappedValue: PrivateAISettingsController(viewModel: enhancementModel))
    }

    var body: some View {
        FluidScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: FluidPageLayout.sectionSpacing) {
                AIEnhancementSettingsView(
                    viewModel: self.viewModel,
                    privateAIController: self.privateAIController,
                    settings: self.viewModel.settings,
                    promptTest: self.viewModel.promptTest,
                    theme: self.theme,
                    activeShortcutRecordingTarget: .constant(nil),
                    shortcutRecordingMessage: .constant(nil)
                )
            }
            .fluidPageContent()
        }
    }
}
