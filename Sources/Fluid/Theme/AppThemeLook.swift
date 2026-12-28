import SwiftUI

extension AppTheme {
    /// Shared monochrome surfaces, controls, text and data colors.
    struct Look {
        static let confirmationWidth: CGFloat = 500
        static let releaseHighlightsWidth: CGFloat = 800
        static let releaseIllustrationHeight: CGFloat = 156
        static let releaseHighlightsExpandedHeight: CGFloat = 630

        /// A surface: its fill (top and bottom may differ for a lit look), its edge and its shadow.
        /// The current look keeps every surface flat with no shadow.
        struct Lit {
            let top: Color
            let bottom: Color
            let edgeTop: Color
            let edgeBottom: Color
            let shadow: Color
            let shadowRadius: CGFloat
            let shadowY: CGFloat

            static func flat(_ fill: Color, edge: Color = .clear) -> Lit {
                Lit(top: fill, bottom: fill, edgeTop: edge, edgeBottom: edge, shadow: .clear, shadowRadius: 0, shadowY: 0)
            }
        }

        struct Action {
            let body: Lit
            let label: Color
        }

        /// Accent light on the outline of the one card a page leads with, as strengths of the
        /// accent color from 0 to 1. The light is brightest along the top and fades down the sides.
        struct Glow {
            /// A point on the way down the card, from 0 (top) to 1 (bottom), and the share of the
            /// light left there.
            struct Stop {
                let at: Double
                let share: Double
            }

            /// The outline itself, at its brightest along the top.
            let rim: Double
            /// How the outline's light falls off down the card.
            let rimFade: [Stop]
            /// How thick the outline is, in points.
            let width: CGFloat
            /// White light along the top of the outline, as if lit from above, so the edge reads raised.
            let shine: Double
            /// The soft light just outside the outline.
            let halo: Double
            /// How the soft light falls off down the card.
            let haloFade: [Stop]
            /// How far the soft light spreads past the outline, in points.
            let spread: CGFloat

            /// The shine covers the top of the outline only.
            static let shineFade = [Stop(at: 0, share: 1), Stop(at: 0.3, share: 0)]
        }

        struct Sun: Equatable {
            let color: Color
            let core: Color
            let rim: Color
            let washOpacity: Double
            let primaryRayOpacity: Double
            let secondaryRayOpacity: Double
        }

        let canvas: Color
        /// Seasonal snow on the canvas.
        let snow: Color
        /// Seasonal sunlight on the canvas.
        let sun: Sun
        /// The sidebar and the window frame around the page.
        let sidebar: Color
        let sheet: Color
        /// Cards.
        let card: Lit
        /// Flat fill for bands inside a card or pop-up.
        let surface: Color
        /// Edges of flat groups such as metric tiles.
        let edge: Color
        /// Lines between rows and sections.
        let divider: Color
        let text: Color
        let secondaryText: Color
        /// Small labels, column headers and notes.
        let tertiaryText: Color
        /// Dot or mark for "in use", "supported" and similar.
        let highlight: Color
        let highlightText: Color
        let highlightFill: Color
        /// Neutral fill for tiles and plain chips. Also the empty track of a bar or heatmap.
        let quietFill: Color
        /// Text fields and search boxes, and their edge when not focused.
        let field: Color
        let fieldEdge: Color
        /// Ink for data: chart bars and lines, filled heatmap squares and progress fills.
        /// Lighter steps of it show less; the track under it is `quietFill`.
        let data: Color
        let tileGlyph: Color
        /// The selected row in a sidebar. Opaque, because the system list paints it as a solid fill.
        let selection: Color
        /// The track of a switch that is on. Also the filled part of a slider.
        let switchOn: Color
        /// The knob on that track. In dark mode it is dark, so "on" is the inverse of "off".
        let switchOnKnob: Color
        let switchOff: Color
        let switchOffKnob: Color
        /// Words a cleanup removed and added, where History shows what changed. The one place
        /// besides the accent where color carries meaning.
        let removed: Color
        let added: Color
        /// The app's only red: the label of a destructive action, and the mark for "recording".
        let destructive: Color
        /// The one main action in a view.
        let primaryAction: Action
        /// Every other action.
        let secondaryAction: Action
        /// The accent outline on the one card a page leads with.
        let glow: Glow
        /// The same accent on a lead search box or text field, kept flat: a raised edge reads odd on a field.
        let fieldGlow: Glow

        private static let red = Color(nsColor: .systemRed)

        static let dark = Look(
            canvas: Color.black,
            snow: Color.white,
            sun: Sun(
                color: Color(rgb: 0xffc561),
                core: Color(rgb: 0xfff7e0),
                rim: Color(rgb: 0xffd684),
                washOpacity: 0.42,
                primaryRayOpacity: 0.46,
                secondaryRayOpacity: 0.22
            ),
            sidebar: Color(red: 0.06, green: 0.06, blue: 0.06),
            sheet: Color(red: 0.071, green: 0.071, blue: 0.075),
            card: .flat(Color.white.opacity(0.04), edge: Color.white.opacity(0.08)),
            surface: Color.white.opacity(0.025),
            edge: Color.white.opacity(0.08),
            divider: Color.white.opacity(0.06),
            text: Color.white,
            secondaryText: Color.white.opacity(0.6),
            tertiaryText: Color.white.opacity(0.4),
            highlight: Color.white.opacity(0.85),
            highlightText: Color.white.opacity(0.8),
            highlightFill: Color.white.opacity(0.08),
            quietFill: Color.white.opacity(0.06),
            field: Color.white.opacity(0.06),
            fieldEdge: Color.clear,
            data: Color.white.opacity(0.85),
            tileGlyph: Color.white.opacity(0.8),
            selection: Color(white: 0.2),
            switchOn: Color(white: 0.92),
            switchOnKnob: Color(white: 0.09),
            switchOff: Color.white.opacity(0.16),
            switchOffKnob: Color(white: 0.75),
            removed: Self.red,
            added: Color.green,
            destructive: Self.red,
            primaryAction: Action(body: .flat(Color.white), label: Color.black),
            secondaryAction: Action(body: .flat(Color.white.opacity(0.08)), label: Color.white.opacity(0.9)),
            // Lit like the iPhone keyboard's dictation button: a bright, slightly white top edge that
            // fades by the middle, so the card reads raised.
            glow: Glow(
                rim: 0.9,
                rimFade: [Glow.Stop(at: 0, share: 1), Glow.Stop(at: 0.55, share: 0.22), Glow.Stop(at: 1, share: 0.09)],
                width: 1.5,
                shine: 0.3,
                halo: 0.3,
                haloFade: [Glow.Stop(at: 0, share: 1), Glow.Stop(at: 1, share: 1)],
                spread: 6
            ),
            fieldGlow: Glow(
                rim: 0.5,
                rimFade: [Glow.Stop(at: 0, share: 1), Glow.Stop(at: 1, share: 0.4)],
                width: 1,
                shine: 0,
                halo: 0.35,
                haloFade: [Glow.Stop(at: 0, share: 1), Glow.Stop(at: 1, share: 1)],
                spread: 6
            )
        )

        /// Paper: warm cream surfaces with warm near-black text.
        static let light = Look(
            canvas: Color(rgb: 0xf0eee6),
            // White vanishes on the cream page, so light mode snow is a cool grey.
            snow: Color(rgb: 0x6f87a3),
            sun: Sun(
                color: Color(rgb: 0xeb9a1c),
                core: Color(rgb: 0xffe08a),
                rim: Color(rgb: 0xeb9a1c),
                washOpacity: 0.34,
                primaryRayOpacity: 0.52,
                secondaryRayOpacity: 0.24
            ),
            sidebar: Color(rgb: 0xe8e6dc),
            sheet: Color(rgb: 0xf7f5ee),
            card: .flat(Color(rgb: 0xfaf9f5), edge: Color(rgb: 0xe3e0d5)),
            surface: Color.black.opacity(0.025),
            edge: Color(rgb: 0xe3e0d5),
            divider: Color(rgb: 0xe8e6dc),
            text: Color(rgb: 0x1f1e1b),
            secondaryText: Color(rgb: 0x5a5954),
            tertiaryText: Color(rgb: 0x73726c),
            highlight: Color.black.opacity(0.8),
            highlightText: Color.black.opacity(0.75),
            highlightFill: Color.black.opacity(0.06),
            quietFill: Color.black.opacity(0.05),
            // Lighter than the cream page with a hairline edge, as on a card: a grey fill darker
            // than the page reads muddy.
            field: Color(rgb: 0xfaf9f5),
            fieldEdge: Color(rgb: 0xe3e0d5),
            data: Color.black.opacity(0.78),
            tileGlyph: Color.black.opacity(0.7),
            selection: Color(rgb: 0xe1ded3),
            switchOn: Color(white: 0.2),
            switchOnKnob: Color.white,
            switchOff: Color.black.opacity(0.16),
            switchOffKnob: Color.white,
            removed: Self.red,
            added: Color.green,
            destructive: Self.red,
            primaryAction: Action(body: .flat(Color(rgb: 0x141413)), label: Color(rgb: 0xfaf9f5)),
            secondaryAction: Action(body: .flat(Color.black.opacity(0.06)), label: Color.black.opacity(0.88)),
            glow: Self.lightGlow,
            fieldGlow: Self.lightGlow
        )

        /// A full colored ring reads as a focus ring on a light page, so the light melts into the
        /// card's own grey edge before the bottom, on cards and fields alike.
        private static let lightGlow = Glow(
            rim: 0.5,
            rimFade: [Glow.Stop(at: 0, share: 1), Glow.Stop(at: 0.85, share: 0)],
            width: 1,
            shine: 0,
            halo: 0.22,
            haloFade: [Glow.Stop(at: 0, share: 1), Glow.Stop(at: 0.85, share: 0)],
            spread: 8
        )
    }
}

/// Text sizes for the refined look. Each role carries its own size, weight and letter spacing,
/// so screens never pick raw sizes.
enum FluidTextRole {
    /// Page heading.
    case pageTitle
    /// One line under a page or panel heading.
    case subtitle
    /// Pop-up heading.
    case sheetTitle
    /// Heading of a detail panel.
    case detailTitle
    /// Title over a group of settings rows.
    case groupTitle
    /// Name of the thing a card or row is about.
    case itemTitle
    /// Name in a dense list row.
    case rowTitle
    /// Running text and fact rows.
    case body
    /// Small labels, column headers, notes and status.
    case label
    /// Big number in a metric tile.
    case metric
    /// Number in a list column.
    case value
    /// Label over a section of a list, such as a day, in small capitals.
    case sectionLabel

    var size: CGFloat {
        switch self {
        case .pageTitle: 34
        case .subtitle: 15
        case .sheetTitle: 17
        case .detailTitle: 22
        case .groupTitle: 15
        case .itemTitle: 20
        case .rowTitle: 14
        case .body: 13
        case .label: 12
        case .metric: 22
        case .value: 16
        case .sectionLabel: 11
        }
    }

    var weight: Font.Weight {
        switch self {
        case .pageTitle, .subtitle, .body, .label: .regular
        default: .medium
        }
    }

    /// Page headings use the serif voice of the Dashboard greeting; everything else is sans.
    var design: Font.Design {
        self == .pageTitle ? .serif : .default
    }

    /// Letter spacing as a share of the size; larger text sits tighter.
    var tracking: CGFloat {
        switch self {
        case .pageTitle: -0.015
        case .detailTitle, .metric: -0.02
        case .sectionLabel: 0.06
        default: -0.01
        }
    }

    var textCase: Text.Case? {
        self == .sectionLabel ? .uppercase : nil
    }

    var font: Font {
        .fluidSystem(size: self.size, weight: self.weight, design: self.design)
    }
}

extension View {
    func fluidText(_ role: FluidTextRole) -> some View {
        self.font(role.font).tracking(role.size * role.tracking).modifier(FluidTextCase(textCase: role.textCase))
    }
}

/// Applies a role's letter case only when it has one, so text inside a container that sets its
/// own case keeps it.
private struct FluidTextCase: ViewModifier {
    let textCase: Text.Case?

    func body(content: Content) -> some View {
        if let textCase {
            content.textCase(textCase)
        } else {
            content
        }
    }
}

private extension Color {
    /// An sRGB color from 0xRRGGBB.
    init(rgb: UInt32) {
        self.init(
            red: Double((rgb >> 16) & 0xff) / 255,
            green: Double((rgb >> 8) & 0xff) / 255,
            blue: Double(rgb & 0xff) / 255
        )
    }
}
