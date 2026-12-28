import Foundation
import SwiftUI

struct OnboardingAIEnhancementStepView: View {
    @ObservedObject var setup: OnboardingAISetupController
    @Binding var finalText: String
    let progressValue: Double
    let glowCenter: UnitPoint
    let shortcuts: [String]
    let isRunning: Bool
    let isListening: Bool
    let isRecordingShortcut: Bool
    let onGlowMove: (CGPoint, CGSize) -> Void
    let onGlowExit: () -> Void
    let onBack: () -> Void
    let onSkip: () -> Void
    let onFinishSetup: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.theme) private var theme
    @ObservedObject private var settings = SettingsStore.shared
    @StateObject private var carouselAutoplay = OnboardingCarouselAutoplay()
    @State private var showPractice = false
    @State private var introductionPlaybackID = UUID()
    @State private var practice = OnboardingPolishPractice()
    @ObservedObject private var contentState = NotchContentState.shared

    private static let overlaySceneOffset: CGFloat = 24

    private static let selectedOverlayImage: NSImage = {
        guard let url = Bundle.main.url(forResource: "OnboardingSmartModeSelected", withExtension: "png"),
              let image = NSImage(contentsOf: url) else { return NSImage() }
        return image
    }()

    /// Hide only the old title area; the menu begins below 36% of the frame.
    private static let heldFrameMask: [Gradient.Stop] = [
        .init(color: .clear, location: 0),
        .init(color: .clear, location: 0.27),
        .init(color: .white, location: 0.35),
        .init(color: .white, location: 0.88),
        .init(color: .clear, location: 1),
    ]
    private static let horizontalFrameMask: [Gradient.Stop] = [
        .init(color: .clear, location: 0),
        .init(color: .white, location: 0.12),
        .init(color: .white, location: 0.88),
        .init(color: .clear, location: 1),
    ]

    private var canNavigate: Bool {
        !self.isRunning && !self.isRecordingShortcut && !self.contentState.isProcessing && !self.isShowingIntroduction
    }

    private var isShowingIntroduction: Bool {
        self.isReady && !self.setup.introductionFinished && !self.reduceMotion
    }

    private var isReady: Bool {
        self.setup.phase == .ready
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                FluidOnboardingLandingBackdrop(glowCenter: self.glowCenter)
                VStack(spacing: 0) {
                    FluidOnboardingCompactProgress(value: self.progressValue)
                        .padding(.top, 28)
                    self.mainContent
                    if !self.isReady {
                        self.offerStatus
                            .padding(.horizontal, 30)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(alignment: .center, spacing: 20) {
                        self.action("Back") {
                            if self.isReady && self.showPractice {
                                self.showPractice = false
                            } else {
                                self.setup.leavePage()
                                self.onBack()
                            }
                        }
                        .keyboardShortcut(.cancelAction)
                        Spacer()
                        if self.isReady && self.showPractice {
                            Button("Skip practice", action: self.onFinishSetup)
                                .fluidAction(size: .large, quiet: true)
                                .disabled(!self.canNavigate)
                            self.action(self.practice.isLast ? "Finish setup" : "Next example", role: .primary) {
                                guard self.canNavigate, self.practice.result != nil else { return }
                                if self.practice.isLast {
                                    self.onFinishSetup()
                                } else {
                                    self.practice.advance(isBusy: !self.canNavigate)
                                }
                            }
                            .disabled(self.practice.result == nil)
                        } else if self.isReady && !self.isShowingIntroduction {
                            if !self.reduceMotion {
                                self.action("Replay") {
                                    self.setup.introductionFinished = false
                                    self.introductionPlaybackID = UUID()
                                }
                            }
                            self.action("Continue", role: .primary) {
                                self.setup.introductionFinished = true
                                self.showPractice = true
                            }
                        } else if !self.isReady {
                            self.offerNavigation
                        }
                    }
                    .padding(.horizontal, FluidOnboardingLayout.footerHorizontalInset)
                    .padding(.bottom, FluidOnboardingLayout.footerBottomInset)
                    .padding(.top, 12)
                    .fixedSize(horizontal: false, vertical: true)
                }
                FluidOnboardingLandingHoverTracker(onMove: self.onGlowMove, onExit: self.onGlowExit)
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .accessibilityHidden(true)
            }
        }
        .overlay {
            if !self.isReady {
                OnboardingCarouselInteractionTracker(autoplay: self.carouselAutoplay)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .task { self.setup.refresh() }
        .onDisappear {
            self.setup.leavePage()
        }
    }

    @ViewBuilder
    private var mainContent: some View {
        if self.isReady {
            OnboardingFittedContent(width: 844, heightAnimation: self.reduceMotion ? nil : .easeInOut(duration: 0.32)) {
                self.introductionScene
                    .frame(maxWidth: 780)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 32)
                    .padding(.top, 36)
                    .padding(.bottom, 24)
            }
        } else {
            // Fit the showcase into the space left above the fixed status and footer.
            OnboardingFittedContent(width: 880) {
                VStack(spacing: 0) {
                    self.hero.padding(.bottom, 16)
                    OnboardingCleanupExampleCarousel(autoplay: self.carouselAutoplay)
                    Text("Research preview · Review your text before sending. Cleanup may make inaccurate changes.")
                        .font(self.theme.typography.caption)
                        .foregroundStyle(.white.opacity(0.46))
                        .multilineTextAlignment(.center)
                        .padding(.top, 12)
                }
                .frame(maxWidth: 880)
                .padding(.horizontal, 32)
                .padding(.top, 16)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var hero: some View {
        VStack(spacing: 10) {
            FluidOnboardingCompactAppIconMark(size: 40)
                .padding(.bottom, 4)
            Text(self.setup.model.map { "Meet \($0.name)" } ?? "Meet Fluid Intelligence")
                .font(.fluidSystem(size: 28, weight: .semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(2)
            Text("Exclusive to FluidVoice. Optimized for your Mac. It turns your spoken words into clear, formatted text. Entirely on your device.")
                .font(.fluidSystem(size: 15, weight: .medium))
                .foregroundStyle(.white.opacity(0.64))
                .multilineTextAlignment(.center)
                .lineSpacing(4)
                .frame(maxWidth: 540)
            if !self.isReady {
                Text("Fluid Intelligence can…")
                    .font(.fluidSystem(size: 20, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.8))
                    .padding(.top, 4)
            }
        }
    }

    private var offerStatus: some View {
        VStack(spacing: 8) {
            if self.setup.phase == .checking, !self.setup.canEnable {
                ProgressView("Finding the right model for your Mac…")
                    .controlSize(.small)
            } else if self.setup.showsPreparationProgress || self.setup.phase == .cancelling {
                self.preparationProgress
                    .transition(.opacity)
            }
            if let error = self.setup.errorMessage {
                FluidWarningLabel(error)
            }
            if self.setup.phase == .unavailable {
                Text("Fluid Intelligence isn't available right now. You can finish setup and try again later.")
                    .font(self.theme.typography.caption)
                    .foregroundStyle(.white.opacity(0.64))
                    .multilineTextAlignment(.center)
                Button("Try again") { self.setup.refresh() }
                    .fluidAction()
            }
        }
        .animation(self.reduceMotion ? nil : .easeInOut(duration: 0.32), value: self.setup.isBusy)
    }

    private var offerNavigation: some View {
        HStack(spacing: 20) {
            if !self.setup.showsPreparationProgress {
                Button("I’ll set it up later") {
                    self.setup.setUpLater()
                    self.onSkip()
                }
                .fluidAction(size: .large, quiet: true)
                .disabled(!self.canNavigate)
            }

            if self.setup.canEnable {
                self.action("Enable", role: .primary) {
                    self.setup.enable { model in
                        guard self.canNavigate else {
                            throw SetupError(message: "Stop dictation, then enable Smart mode again.")
                        }
                        guard let registered = PrivateAIModelRegistry.model(id: model.id) else {
                            throw PrivateAIUnavailableError()
                        }
                        self.persistPrivateAIVerification(registered)
                        self.finalText = ""
                    }
                }
                .keyboardShortcut(.defaultAction)
                .transition(.opacity)
            } else {
                Color.clear.frame(width: 210, height: 48)
                    .accessibilityHidden(true)
            }
        }
        .animation(self.reduceMotion ? nil : .easeInOut(duration: 0.2), value: self.setup.phase == .offered)
    }

    private var preparationProgress: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 7) {
                if self.setup.phase == .downloading {
                    HStack(spacing: 12) {
                        if let fraction = self.setup.progress?.fraction {
                            FluidProgressBar(fraction: fraction)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                        if let bytes = self.setup.progress?.bytes {
                            Text(bytes.replacingOccurrences(of: " downloaded", with: " ready").replacingOccurrences(of: " download", with: ""))
                                .font(self.theme.typography.caption)
                                .foregroundStyle(.white.opacity(0.62))
                                .fluidMonospacedDigit()
                                .fixedSize()
                        }
                    }
                    Text(self.downloadProgressTitle)
                        .font(self.theme.typography.caption)
                        .foregroundStyle(.white.opacity(0.58))
                        .fluidMonospacedDigit()
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(self.preparationStatus)
                            .font(self.theme.typography.captionStrong)
                            .foregroundStyle(.white.opacity(0.62))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if self.setup.phase != .cancelling {
                Button("Cancel") { self.setup.cancel() }
                    .fluidAction()
            }
        }
        .frame(height: 44)
        .padding(16)
        .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(.white.opacity(0.09), lineWidth: 1))
        .frame(maxWidth: 600)
    }

    private var downloadProgressTitle: String {
        guard let fraction = self.setup.progress?.fraction, fraction.isFinite else { return "Preparing…" }
        let percent = min(max(fraction, 0), 1).formatted(.percent.precision(.fractionLength(0)))
        return "Preparing \(percent)"
    }

    private var preparationStatus: String {
        switch self.setup.phase {
        case .loading: "Preparing the model for your Mac. This can take a little while."
        case .cancelling: "Cancelling setup… You can go back or set this up later."
        default: "Preparing Fluid Intelligence…"
        }
    }

    private var introductionScene: some View {
        ZStack(alignment: .top) {
            if self.reduceMotion || self.setup.introductionFinished {
                Color.clear.aspectRatio(1560.0 / 1096.0, contentMode: .fit)
            } else {
                OnboardingOverlayIntroductionView { self.setup.introductionFinished = true }
                    .id(self.introductionPlaybackID)
                    .offset(y: Self.overlaySceneOffset)
                    .allowsHitTesting(false)
            }
            if !self.isShowingIntroduction && !self.showPractice {
                // The still is a 1560 × 1096 video frame. Use exactly the player's
                // aspect-fit canvas and shared offset; never crop or independently size it.
                Image(nsImage: Self.selectedOverlayImage)
                    .resizable()
                    .aspectRatio(1560.0 / 1096.0, contentMode: .fit)
                    .mask {
                        LinearGradient(stops: Self.heldFrameMask, startPoint: .top, endPoint: .bottom)
                            .mask {
                                LinearGradient(stops: Self.horizontalFrameMask, startPoint: .leading, endPoint: .trailing)
                            }
                    }
                    .offset(y: Self.overlaySceneOffset)
                    .accessibilityLabel("The same tilted overlay frame from the video, with Smart selected.")
            }
            Group {
                if self.showPractice {
                    self.tryout
                } else if !self.isShowingIntroduction {
                    self.introductionSummary
                }
            }
            .frame(maxWidth: self.showPractice ? 680 : 600)
            .padding(.top, 28)
        }
        .animation(self.reduceMotion ? nil : .easeOut(duration: 0.45), value: self.setup.introductionFinished)
    }

    private var introductionSummary: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Change modes with one click")
                .font(.fluidSystem(size: 28, weight: .regular, design: .serif))
                .foregroundStyle(.white.opacity(0.94))
            HStack(alignment: .top, spacing: 24) {
                self.modeSummary(
                    name: "Basic",
                    subtitle: "Without Fluid Intelligence",
                    detail: "Keeps your words as spoken, including mistakes.",
                    smart: false
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                self.modeSummary(
                    name: SettingsStore.DictationModeLabels.smart,
                    subtitle: "With Fluid Intelligence",
                    detail: "Removes rambling, fixes mistakes, and formats your text.",
                    smart: true
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(28)
    }

    private func modeSummary(name: String, subtitle: String, detail: String, smart: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Label(name, systemImage: smart ? "sparkles" : "bolt.fill")
                    .font(.fluidSystem(size: 18, weight: .semibold))
                    .foregroundStyle(smart ? Color(red: 0.48, green: 0.72, blue: 1) : .white)
                Text(subtitle)
                    .font(.fluidSystem(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.5))
            }
            Text(detail)
                .font(.fluidSystem(size: 15))
                .foregroundStyle(.white.opacity(0.78))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var tryout: some View {
        OnboardingPolishPracticeView(
            finalText: self.$finalText,
            practice: self.practice,
            isRunning: self.isListening,
            isProcessing: self.contentState.isProcessing,
            isActive: !self.isShowingIntroduction,
            shortcuts: self.shortcuts
        )
        .onChange(of: self.isRunning) { _, running in
            if running { self.practice.beginAttempt() }
        }
        .onChange(of: self.finalText) { _, text in
            self.practice.receive(text)
        }
    }

    private func action(_ title: String, role: FluidActionRole = .secondary, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).frame(minWidth: 96)
        }
        .fluidAction(role, size: .large)
        .disabled(!self.canNavigate)
    }

    private struct SetupError: LocalizedError {
        let message: String
        var errorDescription: String? {
            self.message
        }
    }

    private func persistPrivateAIVerification(_ model: PrivateAIRegisteredModel) {
        let providerID = PrivateAIProviderFeature.shared.providerID
        let providerKey = DictationAIPostProcessingGate.providerKey(for: providerID)
        let modelIDs = PrivateAIModelRegistry.modelIDs()

        var availableModelsByProvider = self.settings.availableModelsByProvider
        availableModelsByProvider[providerKey] = modelIDs
        self.settings.availableModelsByProvider = availableModelsByProvider

        var selectedModelByProvider = self.settings.selectedModelByProvider
        selectedModelByProvider[providerKey] = model.id
        self.settings.selectedModelByProvider = selectedModelByProvider

        var fingerprints = self.settings.verifiedProviderFingerprints
        let fingerprint = PrivateAIProviderFeature.verificationFingerprint(for: model.id)
        fingerprints[providerKey] = fingerprint
        self.settings.verifiedProviderFingerprints = fingerprints
        self.settings.verifiedPrivateAIModelFingerprints[model.id] = fingerprint

        // Smart dictation selects FI independently of the global Edit/Command provider.
        self.settings.setDictationPromptSelection(.privateAI)
        self.settings.onboardingAISkipped = false
        UserDefaults.standard.set(model.id, forKey: PrivateAIIntegrationService.selectedModelDefaultsKey)
    }
}
