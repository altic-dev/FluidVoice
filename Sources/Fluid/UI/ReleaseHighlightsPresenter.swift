import AppKit
import Combine
import SwiftUI

@MainActor
private final class ReleaseHighlightsCoordinator {
    static let shared = ReleaseHighlightsCoordinator()
    private var policy = ReleaseHighlightsPolicy(seenVersions: UserDefaults.standard.stringArray(forKey: ReleaseHighlightsPolicy.seenKey) ?? [])

    func request(owner: UUID, version: String, build: String, eligible: Bool, manual: Bool) -> ReleaseHighlightsPolicy.Session? {
        self.policy.request(owner: owner, version: version, build: build, eligible: eligible, manual: manual)
    }

    func requestManual(owner: UUID) {
        self.policy.requestManual(owner: owner)
    }

    func beginDismiss(id: UUID) -> Bool {
        self.policy.beginDismiss(id: id, acknowledge: true)
    }

    func interrupt(id: UUID) {
        self.policy.interrupt(id: id)
    }

    func abandon(owner: UUID) {
        self.policy.abandon(owner: owner)
    }

    func finishDismiss(id: UUID, eligible: Bool) -> Bool? {
        let result = self.policy.finishDismiss(id: id, eligible: eligible)
        if result == true {
            UserDefaults.standard.set(self.policy.seenVersions, forKey: ReleaseHighlightsPolicy.seenKey)
        }
        return result
    }
}

struct ReleaseHighlightsPresenter: ViewModifier {
    @Binding var requested: Bool
    let popupOpen: Bool
    let isEligible: Bool
    let onExplore: (SidebarItem) -> Void
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var appServices: AppServices
    @ObservedObject private var installations = SpeechModelInstallationSnapshot.shared
    @AppStorage("CohereFastModeOffer1615Answered") private var answered = false
    @State private var launchModel: SettingsStore.SpeechModel?
    @State private var fastModeOffer: CohereFastModeOffer?
    @State private var owner = UUID()
    @State private var host = WindowReference()
    @State private var visible = false
    @State private var processing = false
    @State private var refining = false
    @State private var isPresented = false
    @State private var showsIllustrations = false
    @State private var session: ReleaseHighlightsPolicy.Session?
    @State private var pendingDestination: ReleaseHighlightsContent.Destination?
    private let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    private let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
    private let highlights = ReleaseHighlightsContent.current(hasPrivateAI: PrivateAIProviderFeature.shared.isAvailable)
    private let coordinator = ReleaseHighlightsCoordinator.shared

    private final class WindowReference {
        weak var window: NSWindow?

        /// Explicitly nonisolated: on macOS 15.4+ the synthesized main-actor deinit can abort until the OS runtime has the fix (swiftlang/swift#88036).
        nonisolated deinit {}
    }

    private var canExplore: Bool {
        self.isEligible && !self.processing && !self.refining
    }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .topTrailing) {
                ReviewInvitationBanner(
                    ready: self.visible && self.canExplore && self.scenePhase == .active &&
                        self.session == nil && self.fastModeOffer == nil && !self.popupOpen && self.appServices.isUIReady
                )
            }
            .background(ReleaseHighlightsWindowReader { window in
                self.host.window = window
                self.presentIfNeeded()
            })
            .onGeometryChange(for: Bool.self) { proxy in
                proxy.size.height - proxy.safeAreaInsets.top - proxy.safeAreaInsets.bottom >= AppTheme.Look.releaseHighlightsExpandedHeight
            } action: { self.showsIllustrations = $0 }
            .fluidPopup(
                isPresented: Binding(get: { self.isPresented }, set: { if !$0 { self.close(nil) } }),
                size: .fitted,
                onDismiss: self.didDismiss
            ) {
                ReleaseHighlightsView(
                    canExplore: self.canExplore,
                    showsIllustrations: self.showsIllustrations,
                    version: self.version,
                    content: self.highlights,
                    onClose: self.close
                )
            }
            .cohereFastModeConfirmation(self.$fastModeOffer, cancel: { self.answered = true }) { offer in
                self.answered = true
                self.speechSettings.activateFastMode(offer, fromLaunch: true)
            }
            .onAppear {
                let settings = SettingsStore.shared
                if self.version == "1.6.15", !self.answered, !settings.shouldShowOnboarding, settings.selectedSpeechModel.isCohereV2Model {
                    self.launchModel = settings.selectedSpeechModel
                }
                self.visible = true
                self.presentIfNeeded()
            }
            .onChange(of: self.canOfferFastMode) { _, ready in
                if ready {
                    self.presentIfNeeded()
                } else if !self.canExplore || self.popupOpen || self.launchModel != SettingsStore.shared.selectedSpeechModel {
                    self.fastModeOffer = nil
                }
            }
            .onDisappear {
                self.visible = false
                self.fastModeOffer = nil
                self.launchModel = nil
                self.pendingDestination = nil
                self.session = nil
                self.isPresented = false
                self.coordinator.abandon(owner: self.owner)
            }
            .onChange(of: self.isEligible) { _, _ in self.eligibilityChanged() }
            .onReceive(NotchContentState.shared.$isProcessing.removeDuplicates()) { processing in
                self.processing = processing
                self.eligibilityChanged()
            }
            .onReceive(MeetingSummaryActivityCoordinator.shared.$isProcessing.removeDuplicates()) { refining in
                self.refining = refining
                self.eligibilityChanged()
            }
            .onChange(of: self.scenePhase) { _, phase in
                if phase == .active { self.presentIfNeeded() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in self.presentIfNeeded() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndSheetNotification)) { _ in self.presentIfNeeded() }
            .onChange(of: self.requested) { _, requested in
                guard requested else { return }
                self.coordinator.requestManual(owner: self.owner)
                self.requested = false
                self.presentIfNeeded()
            }
    }

    private var speechSettings: VoiceEngineSettingsViewModel {
        VoiceEngineSettingsViewModel(settings: .shared, appServices: self.appServices)
    }

    private var canOfferFastMode: Bool {
        guard let launchModel, !self.answered, !self.popupOpen, self.canExplore,
              self.appServices.isUIReady, self.installations.canUseModelActions,
              launchModel == SettingsStore.shared.selectedSpeechModel else { return false }
        return !VoiceEngineSettingsViewModel.actionsBlocked(asr: self.appServices.asr, installations: self.installations, allowPreparation: true)
    }

    private func presentIfNeeded(manual: Bool = false) {
        guard self.visible, self.session == nil, self.fastModeOffer == nil, let window = self.host.window,
              window.isKeyWindow, window.attachedSheet == nil, NSApp.isActive else { return }
        guard let session = self.coordinator.request(
            owner: self.owner,
            version: self.version,
            build: self.build,
            eligible: self.canExplore,
            manual: manual
        ) else {
            if self.canOfferFastMode, let launchModel {
                self.fastModeOffer = self.speechSettings.fastModeOffer(for: launchModel, onLaunch: true)
            }
            return
        }
        self.session = session
        self.pendingDestination = nil
        self.isPresented = true
    }

    private func eligibilityChanged() {
        if self.canExplore {
            self.presentIfNeeded()
        } else if let session = self.session {
            self.coordinator.interrupt(id: session.id)
            self.pendingDestination = nil
            self.isPresented = false
        }
    }

    private func close(_ destination: ReleaseHighlightsContent.Destination?) {
        guard let session = self.session, self.coordinator.beginDismiss(id: session.id) else { return }
        self.pendingDestination = self.canExplore ? destination : nil
        self.isPresented = false
    }

    private func didDismiss() {
        guard let session = self.session else { return }
        let result = self.coordinator.finishDismiss(id: session.id, eligible: self.canExplore)
        let destination = self.pendingDestination
        self.session = nil
        self.pendingDestination = nil
        if result == true, self.canExplore, self.visible, let destination {
            switch destination {
            case .meetings: self.onExplore(.meetingTranscription)
            case .dashboard: self.onExplore(.welcome)
            case .aiProviders: self.onExplore(.models)
            case .voiceEngine: AppNavigationRouter.shared.request(.speechModel)
            case .cleanupModel: AppNavigationRouter.shared.request(.previewCleanupModel(PrivateAIModelRegistry.featuredCleanupID))
            case .cleanupStyles: AppNavigationRouter.shared.request(.cleanupStyles)
            }
        } else if result != nil {
            self.presentIfNeeded()
        }
    }
}

/// Reports only attachment changes. Never inspects hardware or polls windows.
private struct ReleaseHighlightsWindowReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context _: Context) -> WindowView {
        let view = WindowView()
        view.onWindow = self.onWindow
        return view
    }

    func updateNSView(_ view: WindowView, context _: Context) {
        view.onWindow = self.onWindow
    }

    final class WindowView: NSView {
        var onWindow: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.onWindow?(self.window)
            }
        }
    }
}

private struct ReviewInvitationBanner: View {
    let ready: Bool
    @ObservedObject private var invitation = YearReviewInvitation.shared
    @Environment(\.controlActiveState) private var state
    @Environment(\.theme) private var theme
    private var available: Bool {
        self.ready && self.state == .key
    }

    var body: some View {
        ZStack {
            if self.available, let year = self.invitation.bannerYear {
                Button {
                    self.invitation.bannerYear = nil
                    AppNavigationRouter.shared.request(.yearReview(YearReviewRequest(year: year, source: .popup)))
                } label: {
                    HStack(spacing: 14) {
                        FluidVoiceBrandIcon(size: 40)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Your year out loud is ready")
                                .fluidText(.rowTitle).foregroundStyle(self.theme.look.text)
                            Text("Open Stats to see your " + String(year) + " highlights.")
                                .fluidText(.body).foregroundStyle(self.theme.look.secondaryText)
                        }
                    }
                    .padding(.trailing, 40)
                }
                .fluidCardButton()
                .overlay(alignment: .trailing) {
                    Button("Dismiss", systemImage: "xmark") { self.invitation.bannerYear = nil }
                        .labelStyle(.iconOnly).fluidAction(size: .icon, quiet: true).help("Dismiss")
                        .padding(.trailing, 14)
                }
                .shadow(color: .black.opacity(0.12), radius: 10, y: 4).padding(18)
            }
        }
        .task(id: self.available ? self.invitation.permissionYear : nil) {
            guard self.available, let year = self.invitation.permissionYear else { return }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            self.invitation.requestPermissionIfNeeded(year: year)
        }
    }
}
