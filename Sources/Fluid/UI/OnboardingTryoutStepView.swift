import SwiftUI

/// The last practice dictation, before and after cleanup.
struct OnboardingTryout: Equatable {
    enum Cleanup: Equatable {
        case notRun
        case running
        case finished(String)
        case failed
    }

    var raw = ""
    var cleanup = Cleanup.notRun
}

/// Whether a model can be used yet. Setup may still be downloading it.
enum OnboardingModelState: Equatable {
    case preparing(status: String, fraction: Double?)
    case failed(String)
    case ready
}

struct OnboardingTryoutStepView: View {
    let tryout: OnboardingTryout
    let language: VoiceEngineLanguage
    let shortcuts: [String]
    let voiceModel: OnboardingModelState
    /// Nil when cleanup isn't used, which leaves one box.
    let cleanupModel: OnboardingModelState?
    let isRunning: Bool
    let isRecordingShortcut: Bool
    let shortcutRecordingMessage: String?
    let onRetryVoiceModel: () -> Void
    let onRetryCleanup: () -> Void
    let onToggleShortcut: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.theme) private var theme
    @State private var isShortcutKeyPressed = false
    @State private var isShortcutGlowActive = false
    @State private var shortcutAnimationRevision = 0

    private static let languageExamples: [String: [String]] = [
        "ar": [
            "ذكرني أن أرسل الملاحظات قبل الخامسة.",
            "اكتب رسالة قصيرة عن اجتماع اليوم.",
        ],
        "de": [
            "Erinnere mich daran, die Notizen vor fünf zu senden.",
            "Schreib eine kurze Nachricht über das heutige Treffen.",
        ],
        "en": [
            "Remind me to send the notes before five.",
            "Write a short update about today's meeting.",
        ],
        "es": [
            "Recuérdame enviar las notas antes de las cinco.",
            "Escribe una breve actualización sobre la reunión de hoy.",
        ],
        "fr": [
            "Rappelle-moi d'envoyer les notes avant cinq heures.",
            "Écris un court message sur la réunion d'aujourd'hui.",
        ],
        "hi": [
            "मुझे पाँच बजे से पहले नोट्स भेजने की याद दिलाना।",
            "आज की मीटिंग के बारे में एक छोटा अपडेट लिखो।",
        ],
        "it": [
            "Ricordami di inviare gli appunti prima delle cinque.",
            "Scrivi un breve aggiornamento sulla riunione di oggi.",
        ],
        "ja": [
            "5時前にメモを送るようにリマインドして。",
            "今日の会議について短い更新を書いて。",
        ],
        "ko": [
            "다섯 시 전에 메모를 보내라고 알려줘.",
            "오늘 회의에 대한 짧은 업데이트를 써줘.",
        ],
        "nl": [
            "Herinner me eraan om de notities voor vijf uur te sturen.",
            "Schrijf een korte update over de vergadering van vandaag.",
        ],
        "pl": [
            "Przypomnij mi, żeby wysłać notatki przed piątą.",
            "Napisz krótką aktualizację o dzisiejszym spotkaniu.",
        ],
        "pt": [
            "Lembre-me de enviar as notas antes das cinco.",
            "Escreva uma breve atualização sobre a reunião de hoje.",
        ],
        "ru": [
            "Напомни мне отправить заметки до пяти.",
            "Напиши короткое обновление о сегодняшней встрече.",
        ],
        "ta": [
            "ஐந்து மணிக்கு முன் குறிப்புகளை அனுப்ப நினைவூட்டு.",
            "இன்றைய கூட்டத்தைப் பற்றி ஒரு குறுகிய புதுப்பிப்பு எழுது.",
        ],
        "uk": [
            "Нагадай мені надіслати нотатки до п'ятої.",
            "Напиши коротке оновлення про сьогоднішню зустріч.",
        ],
        "vi": [
            "Nhắc tôi gửi ghi chú trước năm giờ.",
            "Viết một cập nhật ngắn về cuộc họp hôm nay.",
        ],
        "zh": [
            "提醒我五点前发送笔记。",
            "写一段关于今天会议的简短更新。",
        ],
    ]

    private var placeholder: String {
        guard let example = Self.languageExamples[self.language.id]?.first else {
            return "Say anything in \(self.language.displayName)."
        }
        return "Try saying: \(example)"
    }

    var body: some View {
        self.keyboardCard
            .onAppear {
                self.isShortcutGlowActive = self.isRunning
            }
            .onChange(of: self.isRunning) { _, newValue in
                self.animateShortcutKeyToggle(to: newValue)
            }
    }

    private var keyboardCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                OnboardingShortcutKeycaps(
                    shortcuts: self.shortcuts,
                    isPressed: self.isShortcutKeyPressed,
                    isListening: self.isShortcutGlowActive
                )
                self.shortcutHint
                Spacer(minLength: 0)
                Button(self.isRecordingShortcut ? "Cancel" : "Change", action: self.onToggleShortcut)
                    .fluidAction()
                    .focusable(false)
                    .disabled(self.isRunning)
            }

            HStack(alignment: .top, spacing: 12) {
                self.box(title: self.cleanupModel == nil ? nil : "Raw dictation", isActive: self.isRunning) {
                    switch self.voiceModel {
                    case .ready:
                        self.result(self.tryout.raw, placeholder: self.placeholder)
                    case let .preparing(status, fraction):
                        self.preparing(status, fraction: fraction, note: "You can skip this step. Setup continues in the background.")
                    case let .failed(message):
                        self.failure(message, retry: self.onRetryVoiceModel)
                    }
                }
                if let cleanupModel {
                    self.box(title: "Cleaned up", isActive: false) {
                        switch cleanupModel {
                        case .ready:
                            self.cleanedUp
                        case let .preparing(status, fraction):
                            self.preparing(status, fraction: fraction)
                        case let .failed(message):
                            self.failure(message, retry: self.onRetryCleanup)
                        }
                    }
                }
            }
        }
        .padding(FluidSettingsLayout.rowInset)
        .fluidLit(self.theme.look.card, in: RoundedRectangle(cornerRadius: FluidSettingsLayout.cornerRadius, style: .continuous))
    }

    @ViewBuilder
    private var shortcutHint: some View {
        if self.isRecordingShortcut, let shortcutRecordingMessage, !shortcutRecordingMessage.isEmpty {
            FluidWarningLabel(shortcutRecordingMessage)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
        } else if !self.shortcuts.isEmpty {
            Text("Press once to start, again to stop.")
                .fluidText(.body)
                .foregroundStyle(self.theme.look.secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
        }
    }

    @ViewBuilder
    private var cleanedUp: some View {
        switch self.tryout.cleanup {
        case .notRun:
            // The model can become ready after the last dictation.
            self.result("", placeholder: self.tryout.raw.isEmpty ? "" : "Dictate again to see it cleaned up")
        case .running:
            self.preparing("Cleaning up…", fraction: nil)
        case let .finished(text):
            self.result(text, placeholder: "")
        case .failed:
            FluidWarningLabel("Couldn't clean this up. Dictate again to retry.")
                .padding(16)
        }
    }

    private func box(title: String?, isActive: Bool, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title)
                    .fluidText(.label)
                    .foregroundStyle(self.theme.look.secondaryText)
            }
            content()
                .frame(maxWidth: .infinity, minHeight: 144, maxHeight: 144, alignment: .topLeading)
                .fluidFieldChrome(isFocused: isActive, padding: 0)
        }
        .accessibilityElement(children: .contain)
    }

    private func result(_ text: String, placeholder: String) -> some View {
        FluidScrollView {
            Text(text.isEmpty ? placeholder : text)
                .fluidText(text.isEmpty ? .body : .rowTitle)
                .foregroundStyle(text.isEmpty ? self.theme.look.tertiaryText : self.theme.look.text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
        }
    }

    private func preparing(_ status: String, fraction: Double?, note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(status)
                .fluidText(.body)
                .fluidMonospacedDigit()
                .foregroundStyle(self.theme.look.text)
            FluidProgressBar(fraction: fraction)
            if let note {
                Text(note)
                    .fluidText(.label)
                    .foregroundStyle(self.theme.look.secondaryText)
            }
        }
        .padding(16)
    }

    private func failure(_ message: String, retry: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            FluidWarningLabel(message)
            Button("Try again", action: retry)
                .fluidAction()
        }
        .padding(16)
    }

    private func animateShortcutKeyToggle(to isListening: Bool) {
        self.shortcutAnimationRevision += 1
        let revision = self.shortcutAnimationRevision

        if self.reduceMotion {
            self.isShortcutKeyPressed = false
            self.isShortcutGlowActive = isListening
            return
        }

        withAnimation(.easeOut(duration: 0.055)) {
            self.isShortcutKeyPressed = true
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.11) {
            guard self.shortcutAnimationRevision == revision else {
                return
            }
            withAnimation(.spring(response: 0.18, dampingFraction: 0.72, blendDuration: 0.02)) {
                self.isShortcutKeyPressed = false
                self.isShortcutGlowActive = isListening
            }
        }
    }
}
