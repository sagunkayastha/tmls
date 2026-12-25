import SwiftUI

/// A colour in light and in dark
struct Tone: Sendable, Equatable {
    let light, dark: UInt32
    init(_ light: UInt32, _ dark: UInt32) { (self.light, self.dark) = (light, dark) }

    var ui: UIColor {
        UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            let part = { (shift: UInt32) in CGFloat((hex >> shift) & 0xFF) / 255 }
            return UIColor(red: part(16), green: part(8), blue: part(0), alpha: 1)
        }
    }

    var colour: Color { Color(uiColor: ui) }
}

/// What can be pressed: as text and symbols, and as the ground under white text
struct Accent: Sendable, Equatable {
    let ink, fill: Tone

    static let blue = Accent(ink: Tone(0x005FCC, 0x6CB4FF), fill: Tone(0x0066D6, 0x0066D6))
    static let teal = Accent(ink: Tone(0x006B75, 0x55CBD3), fill: Tone(0x00747F, 0x00747F))
    static let green = Accent(ink: Tone(0x1B6B34, 0x6CCB84), fill: Tone(0x237A3D, 0x237A3D))
    static let indigo = Accent(ink: Tone(0x4B47C4, 0xA9A7FF), fill: Tone(0x5551D0, 0x5551D0))
    static let purple = Accent(ink: Tone(0x7E35AC, 0xD49BF5), fill: Tone(0x8B40BA, 0x8B40BA))
    static let pink = Accent(ink: Tone(0xB01C55, 0xFF92B8), fill: Tone(0xC2255F, 0xC2255F))
    static let clay = Accent(ink: Tone(0x984022, 0xEE9A78), fill: Tone(0xB05030, 0xB05030))
    static let strong = Accent(ink: Tone(0x0040A8, 0x9CCBFF), fill: Tone(0x0040A8, 0x0052CC))
}

/// The colours of a look. Orange is in none of them: it is only for what waits. The contrast of
/// each text on each ground is at least 4.5 to 1 (theme-contrast.py).
struct Theme: Sendable, Equatable {
    /// Under the chat; under cards; cards; the user's messages; code
    let page, desk, card, bubble, code: Tone
    let text, dim: Tone
    var accent: Accent
    var failed = Tone(0xB3261E, 0xFF9A92)
    var added = Tone(0x1B6B34, 0x7FCF8E)

    static let standard = Theme(
        page: Tone(0xFFFFFF, 0x000000), desk: Tone(0xF2F2F7, 0x000000), card: Tone(0xFFFFFF, 0x1C1C1E),
        bubble: Tone(0xEBEBF0, 0x2C2C2E), code: Tone(0xF4F4F7, 0x1C1C1E),
        text: Tone(0x000000, 0xFFFFFF), dim: Tone(0x5C5C63, 0xA6A6AD), accent: .blue)
    /// Dark: the chat of tmls on the phone
    static let clay = Theme(
        page: Tone(0xFAF9F5, 0x1A1917), desk: Tone(0xF1EEE6, 0x1A1917), card: Tone(0xFFFFFF, 0x262522),
        bubble: Tone(0xEAE6DB, 0x100F0E), code: Tone(0xF2EFE7, 0x100F0E),
        text: Tone(0x23211D, 0xECE8E1), dim: Tone(0x5F5B52, 0xA8A399), accent: .clay)
    /// Dark: tmls in the browser
    static let slate = Theme(
        page: Tone(0xF7F9FB, 0x15191F), desk: Tone(0xECF0F4, 0x15191F), card: Tone(0xFFFFFF, 0x1D222A),
        bubble: Tone(0xDFE6ED, 0x2C333D), code: Tone(0xECF0F4, 0x1D222A),
        text: Tone(0x1C232B, 0xE6E6E6), dim: Tone(0x515C68, 0xA3ABB5), accent: .blue)
    static let forest = Theme(
        page: Tone(0xF6F9F4, 0x121A15), desk: Tone(0xE9F0E6, 0x121A15), card: Tone(0xFFFFFF, 0x1B2620),
        bubble: Tone(0xDCE8D8, 0x26352C), code: Tone(0xEAF1E7, 0x1B2620),
        text: Tone(0x1A241D, 0xE3EBE4), dim: Tone(0x4D5B51, 0xA2B0A6), accent: .green)
    /// Black everywhere, and softer text: for the dark
    static let black = Theme(
        page: Tone(0x000000, 0x000000), desk: Tone(0x000000, 0x000000), card: Tone(0x0D0D0D, 0x0D0D0D),
        bubble: Tone(0x171717, 0x171717), code: Tone(0x0D0D0D, 0x0D0D0D),
        text: Tone(0xD6D6D6, 0xD6D6D6), dim: Tone(0x9A9A9A, 0x9A9A9A), accent: .teal)
    static let contrast = Theme(
        page: Tone(0xFFFFFF, 0x000000), desk: Tone(0xFFFFFF, 0x000000), card: Tone(0xF0F0F0, 0x1A1A1A),
        bubble: Tone(0xE2E2E2, 0x2B2B2B), code: Tone(0xF0F0F0, 0x1A1A1A),
        text: Tone(0x000000, 0xFFFFFF), dim: Tone(0x303030, 0xD8D8D8), accent: .strong)
}

/// Comment, text, number, word in code
enum CodeTone {
    static let all = [Tone(0x565B63, 0xA6ABB3), Tone(0xA3231C, 0xFF9A92), Tone(0x0058B8, 0x7DB8FF), Tone(0x7A2FA8, 0xD49BF5)]
}

extension EnvironmentValues {
    @Entry var theme = Theme.standard
}

extension View {
    /// The main button of a page: white text needs a darker ground than the accent as text
    func prominent() -> some View { modifier(Prominent()) }

    /// The ground of a page, also under a list
    func ground(_ tone: Tone) -> some View {
        scrollContentBackground(.hidden).background { tone.colour.ignoresSafeArea() }
    }
}

private struct Prominent: ViewModifier {
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var enabled
    func body(content: Content) -> some View {
        content
            .buttonStyle(.borderedProminent)
            .tint(theme.accent.fill.colour)
            // Else the text of the page, black on the accent in a light look
            .foregroundStyle(enabled ? Color.white : Color.secondary)
    }
}

/// The label of a button in a bar. The colour is in the label: a tint keeps the one it had when the
/// iPad goes from light to dark.
struct BarLabel: View {
    let title: String
    let symbol: String

    init(_ title: String, _ symbol: String) { (self.title, self.symbol) = (title, symbol) }

    var body: some View { Label(title, systemImage: symbol).foregroundStyle(Color.primary) }
}
