import SwiftUI

/// The few shared values the app's chrome is drawn with, so rows, cards and panels in different
/// files agree. Everything sits on a 4 pt grid; colour comes from the system (accent, .secondary,
/// materials), from a Space's own colour, or from a state that means something (see `StateDot`).
enum Chrome {
    /// Corner radius of a row, a small button or a chip.
    static let rowRadius: CGFloat = 6
    /// Corner radius of a card, a tile, the content area, the address row, the find bar.
    static let cardRadius: CGFloat = 8
    /// Corner radius of a floating panel (palette, home field, slid-out sidebar).
    static let panelRadius: CGFloat = 12

    /// Height of a primary list row (a tab, a topic).
    static let rowHeight: CGFloat = 26
    /// Height of a row that belongs to another one (a child terminal, a split chip).
    static let subRowHeight: CGFloat = 24

    /// Fill of a hovered row: `.primary` at this opacity.
    static let hoverOpacity: Double = 0.06
    /// Fill of a selected row: `.primary` at this opacity.
    static let selectedOpacity: Double = 0.12

    /// The box of an icon button in the address row and the sidebar's top strip.
    static let iconButton = CGSize(width: 26, height: 28)
    /// Glyph size inside such a button.
    static let iconGlyph: CGFloat = 12

    /// A section header: "Topics", "Running", "Needs you"…
    static let sectionFont = Font.system(size: 11, weight: .semibold)
    /// A page or sheet title.
    static let titleFont = Font.title2.weight(.medium)
}

/// The one small mark for an agent's or a thread's state, used wherever that state shows:
/// accent while working, orange while it needs the owner, green when done, grey otherwise.
struct StateDot: View {
    enum Kind { case working, needsYou, done, idle, error }

    let kind: Kind
    var size: CGFloat = 6

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
    }

    var color: Color {
        switch kind {
        case .working: .accentColor
        case .needsYou: .orange
        case .done: .green
        case .idle: Color.secondary.opacity(0.6)
        case .error: .red
        }
    }
}

/// A small solid count on a Space circle, a favorite or the tray: white digits on red by default.
struct CountBadge: View {
    let text: String
    var fill: Color = .red

    init(_ count: Int, fill: Color = .red) {
        text = count > 99 ? "99+" : String(count)
        self.fill = fill
    }

    init(text: String, fill: Color = .red) {
        self.text = text
        self.fill = fill
    }

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 9, weight: .semibold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 4)
            .frame(minWidth: 16, minHeight: 16)
            .background(fill, in: Capsule())
            .fixedSize()
    }
}
