import SwiftUI

/// All settings, in tabs. Each change acts at once.
struct SettingsView: View {
    enum Page: Hashable { case look, chat, start, machines, about }

    @Environment(WindowModel.self) private var window

    var body: some View {
        @Bindable var window = window
        TabView(selection: $window.settingsPage) {
            Tab("Look", systemImage: "paintbrush", value: Page.look) { NavigationStack { LookSettings() } }
            Tab("Chat", systemImage: "bubble.left", value: Page.chat) { NavigationStack { ChatSettings() } }
            Tab("Start", systemImage: "house", value: Page.start) { NavigationStack { StartSettings() } }
            Tab("Machines", systemImage: "server.rack", value: Page.machines) { MachineSettings() }
            Tab("About", systemImage: "info.circle", value: Page.about) { NavigationStack { AboutSettings() } }
        }
        .presentationSizing(.page)
    }
}

private struct SettingsBar: ViewModifier {
    @Environment(WindowModel.self) private var window
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content
            .ground(theme.desk)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { window.showsSettings = false } }
            }
    }
}

extension View {
    /// The bar of each page of the settings
    func settingsBar() -> some View { modifier(SettingsBar()) }
}

private struct LookSettings: View {
    @Environment(\.dynamicTypeSize) private var size
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window

    var body: some View {
        @Bindable var preferences = app.preferences
        @Bindable var window = window
        Form {
            Section {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: size.isAccessibilitySize ? 220 : 140), spacing: 14)], spacing: 14) {
                    ForEach(Preferences.Colours.allCases, id: \.self) { colours in
                        Button { withAnimation(.smooth) { preferences.colours = colours } } label: {
                            Tile(colours: colours, chosen: preferences.colours == colours)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(colours.title)
                        .accessibilityAddTraits(preferences.colours == colours ? .isSelected : [])
                        .accessibilityIdentifier("theme \(colours.rawValue)")
                    }
                }
                .padding(.vertical, 6)
                Picker("Light or dark", selection: $preferences.shade) {
                    ForEach(Preferences.Shade.allCases, id: \.self) { Text($0.title) }
                }
                .disabled(preferences.colours.onlyDark)
                .accessibilityIdentifier("shade")
                Picker("Accent colour", selection: $preferences.tint) {
                    ForEach(Preferences.Tint.allCases, id: \.self) { tint in
                        if let accent = tint.accent {
                            Label { Text(tint.rawValue.capitalized) } icon: {
                                Image(systemName: "circle.fill").symbolRenderingMode(.palette).foregroundStyle(accent.ink.colour)
                            }
                        } else {
                            Text("The theme's")
                        }
                    }
                }
                .accessibilityIdentifier("accent")
            } header: {
                Text("Theme")
            } footer: {
                if preferences.colours.onlyDark { Text("Black is always dark.") }
            }
            Section {
                Sample(chat: size.larger(by: preferences.chatSize), code: size.larger(by: preferences.codeSize))
                    // A row of its own for each size: a form keeps the height and the text of the one before
                    .id("sample \(preferences.chatSize) \(preferences.codeSize)")
                slider("Chat", $preferences.chatSize, "chatSize")
                slider("Code and terminal", $preferences.codeSize, "codeSize")
                Picker("Lines", selection: $preferences.roomy) {
                    Text("Normal").tag(false)
                    Text("Roomy").tag(true)
                }
                .accessibilityIdentifier("lines")
            } header: {
                Text("Text")
            } footer: {
                Text("On top of the text size of the iPad, which the whole app follows.")
            }
            Section {
                Picker("Sessions", selection: Binding(get: { window.look }, set: { window.show($0) })) {
                    ForEach(WindowModel.Look.allCases, id: \.self) { Text($0.title) }
                }
                Picker("Overview", selection: $window.showsBoard) {
                    Text("Two halves").tag(false)
                    Text("Board").tag(true)
                }
            } header: {
                Text("Layout")
            }
        }
        .navigationTitle("Look")
        .settingsBar()
    }

    private func slider(_ title: String, _ value: Binding<Int>, _ identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                if value.wrappedValue != 0 {
                    Button("Reset") { value.wrappedValue = 0 }.buttonStyle(.borderless)
                }
            }
            Slider(value: Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0.rounded()) }),
                   in: Double(Preferences.sizes.lowerBound)...Double(Preferences.sizes.upperBound), step: 1) {
                Text(title)
            } minimumValueLabel: {
                Image(systemName: "textformat.size.smaller")
            } maximumValueLabel: {
                Image(systemName: "textformat.size.larger")
            }
            .accessibilityIdentifier(identifier)
        }
    }
}

/// A small chat in the colours of a theme
private struct Tile: View {
    let colours: Preferences.Colours
    let chosen: Bool
    @Environment(\.theme) private var current

    var body: some View {
        let theme = colours.theme
        VStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 6) {
                bar(theme.text, 34).padding(.vertical, 5).padding(.horizontal, 8)
                    .background(theme.bubble.colour, in: .capsule)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                bar(theme.text, 74)
                bar(theme.dim, 52)
                HStack {
                    bar(theme.text, 40).padding(7).background(theme.code.colour, in: .rect(cornerRadius: 6))
                    Spacer()
                    Circle().fill(theme.accent.fill.colour).frame(width: 18, height: 18)
                }
            }
            .padding(10)
            .background(theme.page.colour, in: .rect(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(chosen ? AnyShapeStyle(current.accent.ink.colour) : AnyShapeStyle(.separator), lineWidth: chosen ? 3 : 1)
            }
            Label {
                Text(colours.title).fontWeight(chosen ? .semibold : .regular)
            } icon: {
                if chosen { Image(systemName: "checkmark") }
            }
            .font(.subheadline)
        }
        .contentShape(.rect)
    }

    private func bar(_ tone: Tone, _ width: CGFloat) -> some View {
        Capsule().fill(tone.colour).frame(width: width, height: 4)
    }
}

/// A piece of a chat, as large as the sliders say
private struct Sample: View {
    @Environment(\.theme) private var theme
    /// By hand: the rows of a form get a new environment too late, some not before they are shown again
    let chat: DynamicTypeSize
    let code: DynamicTypeSize

    private static let blocks = MarkdownBlock.blocks(of: """
        All **12 tests** pass. The next step changes two files:
        ```
        make check && make release
        ```
        """)

    var body: some View {
        MarkdownView(blocks: Self.blocks)
            // A form gives its rows a font of a fixed size
            .font(.body)
            .environment(\.codeType, code)
            .dynamicTypeSize(chat)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.page.colour, in: .rect(cornerRadius: 14))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("sample")
    }
}

private struct ChatSettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var preferences = app.preferences
        Form {
            Section {
                Picker("Return", selection: $preferences.returnSends) {
                    Text("Sends").tag(true)
                    Text("New line").tag(false)
                }
                .accessibilityIdentifier("returnSends")
            } header: {
                Text("Keyboard")
            } footer: {
                Text(preferences.returnSends
                    ? "On a real keyboard. Shift and Return make a new line; Cmd and Return always send."
                    : "On a real keyboard. Cmd and Return send.")
            }
            Section {
                Toggle("Show tool steps", isOn: $preferences.showsSteps).accessibilityIdentifier("showsSteps")
            } footer: {
                Text("Files read and commands run, between the replies. Changes to files and failed steps are always shown.")
            }
            Section {
                Toggle("Open at the last line", isOn: $preferences.opensAtEnd).accessibilityIdentifier("opensAtEnd")
            } footer: {
                Text("Off: a chat you left further up opens where you were.")
            }
        }
        .navigationTitle("Chat")
        .settingsBar()
    }
}

private struct AboutSettings: View {
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window

    /// "0.2.0, build 12"
    private static let version: String = {
        let info = Bundle.main.infoDictionary
        let text = { (key: String) in info?[key] as? String ?? "?" }
        return "\(text("CFBundleShortVersionString")), build \(text("CFBundleVersion"))"
    }()

    /// From the profile that the installation put into the app: its property list lies in signed data
    private static let validUntil: Date? = {
        guard let file = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"), let data = try? Data(contentsOf: file),
              let start = data.range(of: Data("<?xml".utf8)), let end = data.range(of: Data("</plist>".utf8)) else { return nil }
        let list = try? PropertyListSerialization.propertyList(from: data[start.lowerBound..<end.upperBound], format: nil)
        return (list as? [String: Any])?["ExpirationDate"] as? Date
    }()

    private static let news = [
        "Start a session with the + over the list, and end one with a long press on it",
        "Settings in one place, with themes, accent colour and text sizes",
        "Photos, camera and files with a message: the + beside it",
        "A computer can be reached through another one",
        "Sessions that a program on another computer runs, as a chat",
    ]

    var body: some View {
        @Bindable var preferences = app.preferences
        Form {
            Section {
                LabeledContent("Version", value: Self.version)
                LabeledContent("Valid until", value: Self.validUntil?.formatted(date: .long, time: .shortened) ?? "Not known")
            } footer: {
                Text("After that day iPadOS opens the app only when it has been installed again. Everything in it stays.")
            }
            Section("What is new") {
                ForEach(Self.news, id: \.self) { Text($0) }
            }
            Section {
                Picker("Problems go to", selection: $preferences.reports) {
                    Text("None").tag(SessionID?.none)
                    ForEach(choices, id: \.self) { Text($0.name).tag(SessionID?.some($0)) }
                }
                .accessibilityIdentifier("reports")
                Button("Report a problem", systemImage: "exclamationmark.bubble") {
                    window.showsSettings = false
                    withAnimation(.smooth) { window.open = preferences.reports }
                }
                .disabled(app.session(preferences.reports) == nil)
                NavigationLink("Log") { LogView(log: app.log) }
            } footer: {
                Text("Opens the chat of that session. Nothing is sent by itself.")
            }
        }
        .navigationTitle("About")
        .settingsBar()
    }

    /// Those that run now, and the chosen one even if it does not
    private var choices: [SessionID] {
        let running = app.sessions.map(\.id)
        return running + [app.preferences.reports].compactMap(\.self).filter { !running.contains($0) }
    }
}
