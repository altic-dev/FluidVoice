import SwiftUI

/// Pointer-only feedback; overlays never change geometry or intercept the native control.
struct MeetingHoverHighlight: View {
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    let isHovered: Bool
    let cornerRadius: CGFloat
    let reduceMotion: Bool

    var body: some View {
        let highlighted = self.isHovered && self.isEnabled
        RoundedRectangle(cornerRadius: self.cornerRadius, style: .continuous)
            .fill(FluidInteractionVisuals.fill(self.theme.palette, isHovered: true))
            .opacity(highlighted ? 1 : 0)
            .animation(self.reduceMotion ? nil : .easeOut(duration: 0.14), value: highlighted)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct MeetingHoverFeedback: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        content
            .overlay {
                MeetingHoverHighlight(isHovered: self.isHovered, cornerRadius: self.cornerRadius, reduceMotion: self.reduceMotion)
            }
            .onHover { self.isHovered = $0 && self.isEnabled }
            .onChange(of: self.isEnabled) { _, enabled in
                if !enabled { self.isHovered = false }
            }
            .onDisappear { self.isHovered = false }
    }
}

extension View {
    func meetingHoverFeedback(cornerRadius: CGFloat = 1000) -> some View {
        self.modifier(MeetingHoverFeedback(cornerRadius: cornerRadius))
    }
}

enum MeetingDocumentSection: Hashable {
    case captions
    case transcript
    case notes
    case summary

    var title: String {
        switch self {
        case .captions: "Captions"
        case .transcript: "Transcript"
        case .notes: "Notes"
        case .summary: "Meet Summary"
        }
    }

    var icon: String {
        switch self {
        case .captions: "captions.bubble"
        case .transcript: "text.alignleft"
        case .notes: "note.text"
        case .summary: "sparkles"
        }
    }
}

/// Meeting titles use the system's editorial face; controls retain the app's native type.
struct MeetingDocumentTitle: View {
    let title: String
    @Environment(\.theme) private var theme

    var body: some View {
        Text(self.title)
            .font(.fluidSystem(.largeTitle, design: .serif).weight(.medium))
            .foregroundStyle(self.theme.palette.primaryText)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Keep the count on the title's baseline and center the actions beside the title.
/// How meeting lists write a meeting's length and start, so every list reads the same.
enum MeetingTimeText {
    static func duration(_ duration: TimeInterval) -> String {
        let totalMinutes = max(0, Int(duration / 60))
        if totalMinutes >= 60 {
            return "\(totalMinutes / 60)h \(totalMinutes % 60)m"
        }
        return "\(max(1, totalMinutes))m"
    }

    /// Same wording as History: "3d ago".
    static func relative(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}

/// Document navigation, deliberately quieter than the primary recording action.
struct MeetingDocumentTabs: View {
    @Binding var selection: MeetingDocumentSection
    var sections: [MeetingDocumentSection] = [.transcript, .notes, .summary]
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: self.theme.metrics.spacing.sm) {
            ForEach(self.sections, id: \.self) { section in
                self.tab(section)
            }
            Spacer(minLength: 0)
        }
        .overlay(alignment: .bottom) {
            // Divider inherits its axis from the surrounding layout, including the toolbar's HStack.
            Rectangle()
                .fill(self.theme.palette.separator)
                .frame(height: 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Meeting document views")
    }

    private func tab(_ section: MeetingDocumentSection) -> some View {
        Button { self.selection = section } label: {
            HStack(spacing: self.theme.metrics.spacing.sm) {
                Image(systemName: section.icon)
                Text(section.title)
            }
        }
        .buttonStyle(FluidTabButtonStyle(isSelected: self.selection == section))
        .accessibilityLabel(section.title)
        .accessibilityAddTraits(self.selection == section ? .isSelected : [])
    }
}
