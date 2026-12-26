import SwiftUI

/// How the app looks and behaves, the same in all windows. Each change acts at once and is kept.
@MainActor @Observable
final class Preferences {
    enum Shade: String, CaseIterable {
        case system, light, dark

        var title: String {
            switch self {
            case .system: "Follow the iPad"
            case .light: "Light"
            case .dark: "Dark"
            }
        }
    }

    enum Colours: String, CaseIterable {
        case standard, clay, slate, forest, black, contrast

        var title: String {
            switch self {
            case .standard: "Standard"
            case .clay: "Clay"
            case .slate: "Slate"
            case .forest: "Forest"
            case .black: "Black"
            case .contrast: "High contrast"
            }
        }

        var theme: Theme {
            switch self {
            case .standard: .standard
            case .clay: .clay
            case .slate: .slate
            case .forest: .forest
            case .black: .black
            case .contrast: .contrast
            }
        }

        var onlyDark: Bool { self == .black }
    }

    /// Without orange: that is only for what waits
    enum Tint: String, CaseIterable {
        case theme, blue, teal, green, indigo, purple, pink

        /// None: the theme's own
        var accent: Accent? {
            switch self {
            case .theme: nil
            case .blue: .blue
            case .teal: .teal
            case .green: .green
            case .indigo: .indigo
            case .purple: .purple
            case .pink: .pink
            }
        }
    }

    /// Steps of Apple's text sizes, on top of the iPad's own
    static let sizes = -3...6

    var shade: Shade { didSet { keep(shade.rawValue, "shade") } }
    var colours: Colours { didSet { keep(colours.rawValue, "colours") } }
    var tint: Tint { didSet { keep(tint.rawValue, "tint") } }
    var chatSize: Int { didSet { keep(chatSize, "chatSize") } }
    var codeSize: Int { didSet { keep(codeSize, "codeSize") } }
    var roomy: Bool { didSet { keep(roomy, "roomy") } }
    /// On a real keyboard; the screen's own always makes a new line
    var returnSends: Bool { didSet { keep(returnSends, "returnSends") } }
    var showsSteps: Bool { didSet { keep(showsSteps, "showsSteps") } }
    /// Else at the place where the user left the chat
    var opensAtEnd: Bool { didSet { keep(opensAtEnd, "opensAtEnd") } }
    /// The computers whose sessions the list does not show
    var folded: Set<UUID> { didSet { keep(folded.map(\.uuidString), "folded") } }
    /// The session that hears of problems with this app
    var reports: SessionID? { didSet { keep(try? JSONEncoder().encode(reports), "reports") } }

    init() {
        let saved = UserDefaults.standard
        shade = saved.string(forKey: "shade").flatMap(Shade.init) ?? .system
        colours = saved.string(forKey: "colours").flatMap(Colours.init) ?? .standard
        tint = saved.string(forKey: "tint").flatMap(Tint.init) ?? .theme
        let size = { (key: String) in min(max(saved.integer(forKey: key), Self.sizes.lowerBound), Self.sizes.upperBound) }
        chatSize = size("chatSize")
        codeSize = size("codeSize")
        roomy = saved.bool(forKey: "roomy")
        returnSends = saved.object(forKey: "returnSends") as? Bool ?? true
        showsSteps = saved.object(forKey: "showsSteps") as? Bool ?? true
        opensAtEnd = saved.object(forKey: "opensAtEnd") as? Bool ?? true
        folded = Set((saved.stringArray(forKey: "folded") ?? []).compactMap(UUID.init))
        reports = saved.data(forKey: "reports").flatMap { try? JSONDecoder().decode(SessionID?.self, from: $0) }
    }

    var theme: Theme {
        var theme = colours.theme
        if let accent = tint.accent { theme.accent = accent }
        return theme
    }

    var style: UIUserInterfaceStyle {
        if colours.onlyDark { return .dark }
        return switch shade {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }

    private func keep(_ value: Any?, _ key: String) { UserDefaults.standard.set(value, forKey: key) }
}

extension DynamicTypeSize {
    func larger(by steps: Int) -> DynamicTypeSize {
        let all = Self.allCases
        let at = (all.firstIndex(of: self) ?? 3) + steps
        return all[min(max(at, 0), all.count - 1)]
    }

    /// For what is drawn by UIKit
    func scaled(_ points: CGFloat) -> CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(self))
        return UIFontMetrics(forTextStyle: .body).scaledValue(for: points, compatibleWith: traits)
    }
}

extension EnvironmentValues {
    /// The text sizes of the chat, and of code and the terminal
    @Entry var chatType = DynamicTypeSize.large
    @Entry var codeType = DynamicTypeSize.large
    @Entry var roomy = false
}

/// Gives the window it is in the theme: sheets, menus and alerts have it too
struct WindowStyle: UIViewRepresentable {
    let style: UIUserInterfaceStyle

    final class Finder: UIView {
        var style = UIUserInterfaceStyle.unspecified { didSet { window?.overrideUserInterfaceStyle = style } }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            window?.overrideUserInterfaceStyle = style
        }
    }

    func makeUIView(context: Context) -> Finder {
        let view = Finder()
        view.isUserInteractionEnabled = false
        view.style = style
        return view
    }

    func updateUIView(_ view: Finder, context: Context) { if view.style != style { view.style = style } }
}
