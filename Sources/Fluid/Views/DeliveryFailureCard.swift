import SwiftUI

/// Overlay card shown when a transcript could not be delivered. Copy is the
/// single primary action; the card dismisses itself after `autoDismissDelay`.
struct DeliveryFailureCard: View {
    let title: String
    let detail: String?
    let transcript: String
    let fontSize: CGFloat
    let compact: Bool
    let maxWidth: CGFloat
    let onDismiss: () -> Void

    static let autoDismissDelay: TimeInterval = 10

    @State private var didCopy = false
    @State private var autoDismissWorkItem: DispatchWorkItem?

    var body: some View {
        VStack(alignment: .leading, spacing: self.compact ? 0 : 10) {
            HStack(alignment: .top, spacing: 10) {
                self.glyph
                VStack(alignment: .leading, spacing: 2) {
                    Text(self.title)
                        .font(.fluidSystem(size: self.fontSize, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.95))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let detail {
                        Text(detail)
                            .font(.fluidSystem(size: max(self.fontSize - 2, 10), weight: .regular))
                            .foregroundStyle(.white.opacity(0.58))
                            .lineLimit(self.compact ? 1 : 2)
                            .truncationMode(.tail)
                            .fixedSize(horizontal: false, vertical: !self.compact)
                    }
                }
                Spacer(minLength: 6)
                if self.compact {
                    self.copyButton(fullWidth: false)
                }
                self.closeButton
            }
            if !self.compact {
                self.copyButton(fullWidth: true)
            }
        }
        .frame(maxWidth: self.maxWidth, alignment: .leading)
        .onAppear(perform: self.scheduleAutoDismiss)
        .onDisappear(perform: self.cancelAutoDismiss)
        .onChange(of: self.transcript) { _, _ in
            self.didCopy = false
            self.scheduleAutoDismiss()
        }
    }

    private var glyph: some View {
        Image(systemName: "text.cursor")
            .font(.fluidSystem(size: max(self.fontSize - 1, 10), weight: .semibold))
            .foregroundStyle(.white.opacity(0.92))
            .frame(width: 26, height: 26)
            .background(Circle().fill(Color.white.opacity(0.12)))
            .accessibilityHidden(true)
    }

    private var closeButton: some View {
        FluidCloseButton(title: "Dismiss", action: self.dismiss)
    }

    private func copyButton(fullWidth: Bool) -> some View {
        Button(action: self.copy) {
            Label(self.didCopy ? "Copied" : "Copy transcript", systemImage: self.didCopy ? "checkmark" : "doc.on.doc")
        }
        .fluidAction(fillsWidth: fullWidth)
        .help("Copy transcript")
    }

    private func copy() {
        guard ClipboardService.copyToClipboard(self.transcript) else {
            self.didCopy = false
            self.scheduleAutoDismiss()
            return
        }
        withAnimation(.easeOut(duration: 0.18)) { self.didCopy = true }
        self.cancelAutoDismiss()
        let workItem = DispatchWorkItem {
            guard self.didCopy else { return }
            self.dismiss()
        }
        self.autoDismissWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1, execute: workItem)
    }

    private func dismiss() {
        self.cancelAutoDismiss()
        self.onDismiss()
    }

    private func scheduleAutoDismiss() {
        self.cancelAutoDismiss()
        let workItem = DispatchWorkItem { self.onDismiss() }
        self.autoDismissWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.autoDismissDelay, execute: workItem)
    }

    private func cancelAutoDismiss() {
        self.autoDismissWorkItem?.cancel()
        self.autoDismissWorkItem = nil
    }
}
