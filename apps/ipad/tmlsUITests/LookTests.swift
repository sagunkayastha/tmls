import XCTest

/// The real app in the simulator against two throwaway hosts on the same Mac, which `ui-test.sh`
/// starts: made-up Claudes and a shell. Files in the shared folder are how the two sides talk.
@MainActor
final class LookTests: XCTestCase {
    private let environment = ProcessInfo.processInfo.environment
    private lazy var folder = URL(filePath: environment["TMLS_FOLDER"] ?? "/tmp/tmls-ui")
    private let app = XCUIApplication()
    /// The first word of the pictures' names
    private var part = ""
    private var shots = 0
    private var looks = 0

    private func shot(_ name: String) throws {
        shots += 1
        try XCUIScreen.main.screenshot().pngRepresentation
            .write(to: folder.appending(path: "shots/\(part)-\(String(format: "%02d", shots))-\(name).png"))
    }

    private func read(_ name: String) -> String? {
        try? String(contentsOf: folder.appending(path: name), encoding: .utf8)
    }

    /// Types a command that writes `name`, and gives what it wrote
    private func run(_ command: String, _ name: String) -> String {
        app.typeText("\(command) > \(folder.path())/\(name)\n")
        for _ in 0..<100 {
            if let text = read(name), text.hasSuffix("\n") { return text }
            Thread.sleep(forTimeInterval: 0.1)
        }
        XCTFail("nothing in \(name)")
        return ""
    }

    private func fill(_ field: String, _ text: String) {
        let element = app.textFields[field]
        XCTAssertTrue(element.waitForExistence(timeout: 5), "no field \(field)")
        element.tap()
        element.typeText(text)
    }

    private func any(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    private func text(_ part: String) -> XCUIElement {
        app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
    }

    private func appears(_ element: XCUIElement, _ what: String, within seconds: TimeInterval = 20) {
        XCTAssertTrue(element.waitForExistence(timeout: seconds), "missing: \(what)")
    }

    /// ui-test.sh sees the file and changes the simulator: XCUIDevice's own way changed nothing
    private func appearance(_ name: String) throws {
        looks += 1
        try name.write(to: folder.appending(path: "look-\(looks)"), atomically: true, encoding: .utf8)
        for _ in 0..<700 where read("look-\(looks)-set") == nil { Thread.sleep(forTimeInterval: 0.1) }
        XCTAssertNotNil(read("look-\(looks)-set"), "the simulator is not \(name)")
        Thread.sleep(forTimeInterval: 2)
    }

    private func openSession(_ name: String) {
        let row = any("session \(name)")
        openList()
        app.buttons["All"].firstMatch.tap()
        appears(row, name)
        row.tap()
        // The rows move when a host comes back, also between finding one and the tap
        if !app.navigationBars[name].waitForExistence(timeout: 8) { row.tap() }
        appears(app.navigationBars[name], "\(name) open")
    }

    /// With its middle on the screen; what a panel holds stays to the side of it when closed
    private func onScreen(_ element: XCUIElement) -> Bool {
        element.exists && element.frame.width > 0 && app.frame.contains(CGPoint(x: element.frame.midX, y: element.frame.midY))
    }

    /// Out of sight the list is not there for the test either
    private func openList() {
        if !onScreen(any("look")) { any("listButton").tap() }
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(onScreen(any("look")), "no list")
    }

    /// With one finger, in parts of the app's width
    private func slide(from start: Double, to end: Double, at height: Double = 0.4) {
        app.coordinate(withNormalizedOffset: CGVector(dx: start, dy: height))
            .press(forDuration: 0.02, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: end, dy: height)))
        Thread.sleep(forTimeInterval: 1)
    }

    override func tearDown() async throws {
        guard (testRun?.failureCount ?? 0) > 0 else { return }
        try shot("failed")
        try app.debugDescription.write(to: folder.appending(path: "shots/\(part)-failed.txt"), atomically: true, encoding: .utf8)
    }

    /// `more` goes into the port field, which holds 22: the result is the same wherever the cursor is
    private func addHost(_ name: String, at host: String = "127.0.0.1", second: String? = nil, port more: String) {
        any("addHost").tap()
        fill("Name", name)
        fill("Host", host)
        if let second { fill("Second address", second) }
        fill("Port", more)
        fill("User", environment["TMLS_USER"]!)
        app.buttons["Save"].tap()
        appears(any("addHost"), "the list of hosts")
    }

    /// The first start: two hosts and their questions. Every part begins here, with hosts and a
    /// simulator of its own.
    private func connect(_ part: String) throws {
        self.part = part
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()

        appears(app.buttons["Add a host"], "the first start")
        try shot("first-start")
        app.buttons["Add a host"].tap()
        let key = app.staticTexts["publicKey"]
        appears(key, "the key")
        // On the screen only its two ends are shown
        let line = (key.value as? String).flatMap { $0.hasPrefix("ssh-") ? $0 : nil } ?? key.label
        XCTAssertNotNil(line.wholeMatch(of: /ssh-ed25519 [A-Za-z0-9+\/=]{60,} tmls-ipad/), "not the whole key: \(line.count) letters")
        try (line + "\n").write(to: folder.appending(path: "authorized_keys"), atomically: true, encoding: .utf8)
        addHost("desk", port: "22")
        // Nothing answers at its first address
        addHost("laptop", at: "away.invalid", second: "127.0.0.1", port: "222")
        try shot("hosts")
        app.buttons["Done"].tap()

        // The fingerprints are the hosts', and nothing goes on without a yes
        let trust = app.buttons["Trust this host"]
        appears(trust, "the question about desk")
        XCTAssertTrue(text(environment["TMLS_DESK"]!).exists, "another fingerprint")
        XCTAssertFalse(any("session api-refactor").exists)
        try shot("host-key")
        trust.tap()
        appears(text(environment["TMLS_LAPTOP"]!), "the question about laptop")
        trust.tap()
        Thread.sleep(forTimeInterval: 1.5)
        openList()

        for name in ["api-refactor", "search-index", "demo", "greeting", "notes-cli", "web-page"] {
            // Some of GitHub's Macs take half a minute for the first list
            appears(any("session \(name)"), name, within: 90)
        }
        // From here on a fault does not hide the next one
        continueAfterFailure = true
    }

    /// The short look at every build: it opens in the chat with the question card whole, the list
    /// and the files slide in and out, a link opens its file, the two buttons, the cards
    func testSmoke() throws {
        try connect("smoke")
        startInMainChat()
        let (command, approve) = (any("dialogText"), app.buttons["Approve"])
        appears(command, "the command")
        inSight(command, "the command")
        inSight(approve, "the answers")
        any("attach").tap()
        appears(app.buttons["Photos"], "the ways to add something")
        XCTAssertTrue(app.buttons["Files"].exists, "files to add")
        try shot("attach")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
        XCTAssertTrue(onScreen(any("mainButton")) && onScreen(any("overviewButton")), "the two buttons")
        try shot("chat")

        // The list from the left, and back
        slide(from: 0.3, to: 0.75)
        XCTAssertTrue(onScreen(any("session api-refactor")), "the main session")
        XCTAssertFalse(onScreen(any("session search-index")), "Main has more than the main sessions")
        try shot("list-main")
        app.buttons["All"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(onScreen(any("session search-index")), "no list after the slide")
        XCTAssertTrue(onScreen(any("machine desk")) && onScreen(any("machine laptop")), "a heading for each computer")
        try shot("list")
        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText("web-")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(onScreen(any("session web-page")) && !any("session api-refactor").exists, "the search")
        try shot("search")
        search.buttons.firstMatch.tap()
        hideKeyboard()
        // The chat stands beside it and can be used
        let edge = any("tabs").frame.maxX
        XCTAssertGreaterThanOrEqual(command.frame.minX, edge, "the list lies over the question")
        XCTAssertTrue(command.isHittable && approve.isHittable, "the chat cannot be used beside the list")
        let line = text("All 12 tests")
        let before = line.frame.minY
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.25))
            .press(forDuration: 0.02, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.4)))
        Thread.sleep(forTimeInterval: 0.2)
        print("chat beside the list moved from \(before) to \(line.frame.minY)")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.2)).tap()
        any("session greeting").tap()
        appears(app.navigationBars["greeting"], "another session beside the list")
        hideKeyboard()
        XCTAssertTrue(onScreen(any("session api-refactor")), "the list closed by itself")
        try shot("list-stays")
        any("session api-refactor").tap()
        appears(command, "the command again")
        hideKeyboard()
        slide(from: 0.6, to: 0.15)
        XCTAssertFalse(onScreen(any("session search-index")), "the list stays after the slide back")

        // The files from the right
        slide(from: 0.7, to: 0.2)
        appears(any("file plan.md"), "the files")
        let files = any("files").frame
        XCTAssertLessThanOrEqual(command.frame.maxX, files.minX, "the command lies under the files")
        XCTAssertLessThanOrEqual(approve.frame.maxX, files.minX, "the answers lie under the files")
        try shot("files")
        endInSight("beside the files")
        any("file plan.md").tap()
        appears(any("page"), "the page")
        appears(any("table"), "the table in it")
        Thread.sleep(forTimeInterval: 1)
        try shot("file-page")
        any("fillFiles").tap()
        Thread.sleep(forTimeInterval: 1)
        try shot("file-full")
        any("closeFiles").tap()
        Thread.sleep(forTimeInterval: 1)
        let link = app.links["chart.png"].firstMatch
        appears(link, "the link in the reply")
        link.tap()
        appears(any("picture"), "the picture behind the link")
        Thread.sleep(forTimeInterval: 1)
        try shot("file-link")
        slide(from: 0.2, to: 0.7)
        XCTAssertFalse(onScreen(any("closeFiles")), "the files stay after the slide back")

        any("overviewButton").tap()
        appears(app.navigationBars["Overview"], "the overview")
        inSight(any("half 1"), "the first half")
        inSight(any("half 2"), "the second half")
        Thread.sleep(forTimeInterval: 1)
        try shot("overview")
        app.buttons["Board"].firstMatch.tap()
        appears(any("oldest question"), "the oldest question")
        appears(any("board notes-cli"), "a card")
        XCTAssertTrue(any("board machine desk").exists && any("board machine laptop").exists, "a heading for each computer on the board")
        Thread.sleep(forTimeInterval: 1)
        try shot("board")
        any("overviewOrBoard").buttons["Overview"].tap()
        // A line leads to its agent or, with its title written but not sent, to the main session
        any("line greeting").tap()
        appears(app.buttons["Talk to agent"], "the choices of a line")
        try shot("overview-line")
        app.buttons["Talk to agent"].tap()
        appears(app.navigationBars["greeting"], "the agent")
        any("overviewButton").tap()
        any("line greeting").tap()
        app.buttons["Talk to api-refactor"].tap()
        appears(app.navigationBars["api-refactor"], "the main session")
        XCTAssertEqual(any("message").value as? String, "greeting", "the title in the message box")
        hideKeyboard()
        any("overviewButton").tap()
        any("heading 1").tap()
        appears(app.navigationBars["api-refactor"], "the main session after the heading")
        any("overviewButton").tap()
        any("mainButton").tap()
        appears(app.navigationBars["api-refactor"], "the main session after its button")
        hideKeyboard()
        XCUIDevice.shared.orientation = .portrait
        Thread.sleep(forTimeInterval: 2)
        inSight(command, "the command upright")
        XCTAssertTrue(onScreen(any("mainButton")) && onScreen(any("overviewButton")), "the two buttons upright")
        try shot("chat-upright")
        endInSight("upright")
        slide(from: 0.8, to: 0.2)
        appears(any("closeFiles"), "the files upright")
        try shot("files-upright")
        any("closeFiles").tap()
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 2)

        // A new session, and its end after a question
        openList()
        any("newSession").tap()
        appears(any("folder ~"), "the folders")
        try shot("new-session")
        any("anotherFolder").tap()
        appears(any("inside projects"), "a folder in the home folder")
        let folders = app.searchFields["Folder in here"]
        folders.tap()
        folders.typeText("nothing like it")
        XCTAssertTrue(any("inside projects").waitForNonExistence(timeout: 5), "the search leaves everything")
        folders.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 15) + "PROJ")
        appears(any("inside projects"), "the folder that was looked for")
        try shot("folder-search")
        any("inside projects").tap()
        appears(app.navigationBars["projects"], "the folder")
        Thread.sleep(forTimeInterval: 1)
        any("useFolder").tap()
        app.swipeUp()
        choose("agent", "shell")
        fill("newName", "fresh")
        try shot("new-session-chosen")
        any("startSession").tap()
        appears(app.navigationBars["fresh"], "the new session")
        Thread.sleep(forTimeInterval: 1)
        try shot("new-session-open")
        openList()
        app.buttons["All"].firstMatch.tap()
        appears(any("session fresh"), "the new session in the list", within: 30)
        any("session fresh").press(forDuration: 1.2)
        app.buttons["End Session…"].firstMatch.tap()
        appears(app.alerts.firstMatch, "the question before the end")
        try shot("end-session")
        app.alerts.buttons["End Session"].tap()
        XCTAssertTrue(any("session fresh").waitForNonExistence(timeout: 15), "it still runs")

        // The other look: the same question on a card
        openList()
        any("look").tap()
        app.buttons["One question at a time"].firstMatch.tap()
        appears(any("card api-refactor"), "the card")
        inSight(any("dialogText"), "the command on the card")
        inSight(approve, "the answers on the card")
        XCTAssertGreaterThan(any("dialogText").frame.height, 60, "Approve without a readable command")
        Thread.sleep(forTimeInterval: 1)
        try shot("questions")
        app.buttons["Later"].tap()
        appears(any("card greeting"), "the next card")
        app.buttons["Open session"].tap()
        appears(app.navigationBars["greeting"], "the session of the card")
        Thread.sleep(forTimeInterval: 1)
        try shot("questions-session")
    }

    private func openSettings(_ page: String) {
        any("settingsButton").tap()
        settingsPage(page)
    }

    private func settingsPage(_ page: String) {
        let tab = app.buttons[page].firstMatch
        appears(tab, "the settings' tab \(page)")
        tab.tap()
        Thread.sleep(forTimeInterval: 1)
    }

    /// Every page of the settings in light, dark and with large text; a theme, the sizes and the
    /// switches act at once, leave the chat where it is, and are there after a new start
    func testSettings() throws {
        try connect("settings")
        startInMainChat()
        let pages = ["Look", "Chat", "Start", "Machines", "About"]
        let line = text("All 12 tests")
        appears(line, "the chat")
        let small = line.frame.height
        for look in ["light", "dark"] {
            try appearance(look)
            openSettings("Look")
            for page in pages {
                settingsPage(page)
                try shot("\(page.lowercased())-\(look)")
            }
            app.buttons["Done"].firstMatch.tap()
            openList()
            try shot("chat-\(look)")
            any("listButton").tap()
        }
        try appearance("light")
        for theme in ["clay", "slate", "forest", "black", "contrast"] {
            openSettings("Look")
            any("theme \(theme)").tap()
            app.buttons["Done"].firstMatch.tap()
            Thread.sleep(forTimeInterval: 1)
            try shot("chat-\(theme)")
            XCTAssertTrue(line.exists, "the chat after \(theme)")
        }
        openSettings("Look")
        any("theme clay").tap()
        let sample = any("sample")
        let before = sample.frame.height
        // Up first: a slider under the edge of the sheet would be pulled beside the sheet, which closes it
        app.swipeUp()
        // One drag may end short of it
        for slider in ["chatSize", "codeSize", "chatSize", "codeSize"] { any(slider).adjust(toNormalizedSliderPosition: 1) }
        try shot("look-sliders")
        app.swipeDown()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertGreaterThan(sample.frame.height, before * 1.15, "the sample does not grow")
        try shot("look-sizes")
        app.buttons["Done"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 1)
        hideKeyboard()
        try shot("chat-large")
        endInSight("with large text")
        app.terminate()
        app.launch()
        appears(app.navigationBars["api-refactor"], "the main session after a new start")
        appears(line, "the chat after a new start")
        hideKeyboard()
        XCTAssertGreaterThan(line.frame.height, small * 1.3, "the size was not kept")
        openSettings("Chat")
        let steps = any("showsSteps").switches.firstMatch
        (steps.exists ? steps : any("showsSteps")).tap()
        app.buttons["Done"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 1)
        try shot("chat-without-steps")
        // The iPad's own size on top of nothing
        openSettings("Look")
        app.swipeUp()
        any("chatSize").adjust(toNormalizedSliderPosition: 0.34)
        any("codeSize").adjust(toNormalizedSliderPosition: 0.34)
        app.buttons["Done"].firstMatch.tap()
        try appearance("size-accessibility-extra-extra-extra-large")
        openSettings("Look")
        for page in pages {
            settingsPage(page)
            try shot("\(page.lowercased())-largest")
        }
        XCUIDevice.shared.orientation = .portrait
        Thread.sleep(forTimeInterval: 2)
        for page in pages {
            settingsPage(page)
            try shot("\(page.lowercased())-largest-upright")
        }
        app.buttons["Done"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 1)
        try shot("chat-largest-upright")
        XCTAssertTrue(onScreen(any("settingsButton")), "the settings' button upright")
    }

    /// An app that starts in the main chat, without the list
    private func startInMainChat() {
        openSettings("Start")
        choose("mainSession", "api-refactor on desk")
        app.buttons["Done"].tap()
        app.terminate()
        app.launch()
        appears(app.navigationBars["api-refactor"], "the main session")
        hideKeyboard()
        // The simulator may say late that it has a real keyboard, and then shows its own
        for _ in 0..<3 where !any("dialogText").waitForExistence(timeout: 10) { hideKeyboard() }
    }

    /// A question, its whole command, a message that waits, the answer
    func testQuestion() throws {
        try connect("question")
        startInMainChat()
        openSession("api-refactor")
        appears(text("I will move the payment columns"), "the chat")
        let command = any("dialogText")
        appears(command, "the command")
        appears(text("make migrate ENV=staging \\\n  && make check ENV=staging"), "all of the command")
        inSight(command, "the command beside the open list")
        inSight(app.buttons["Approve"], "the answers beside the open list")
        try shot("question")
        try appearance("dark")
        try shot("question-dark")
        try appearance("light")
        let message = any("message")
        message.tap()
        message.typeText("Then tell me how long it took")
        app.buttons["Send"].tap()
        appears(text("Goes out after the answer"), "the queued message")
        try shot("queued")
        // No Approve without the command: with little room the card is one line
        if !app.buttons["Approve"].exists {
            any("showQuestion").tap()
            appears(app.buttons["Approve"], "the answers after Show")
        }
        XCTAssertGreaterThan(any("dialogText").frame.height, 60, "Approve without a readable command")
        XCTAssertTrue(text("make migrate ENV=staging").isHittable, "the command is not in sight")
        try shot("shown-again")
        app.buttons["Approve"].tap()
        // "Approved" stands there for 1.2 s, and one look by the test can take longer
        try shot("approved")
        appears(text("That worked."), "the reply")
        appears(any("writing"), "the reply while Claude writes it", within: 30)
        try shot("writing")
        appears(text("You wrote 29 characters"), "the queued message has gone out", within: 30)
        waitUntilGone(any("writing"))
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'You wrote 29'")).count, 1, "the reply is there twice")
        try shot("chat")

        // To the next question, and no
        any("nextQuestion").tap()
        appears(app.navigationBars["greeting"], "the next question")
        appears(text("Do you want to make this edit to greeting.txt?"), "the edit")
        try shot("next-question")
        app.buttons["Reject"].tap()
        appears(text("Interrupted"), "the rejection in the chat")

        // A question the app does not read has no Approve
        any("nextQuestion").tap()
        appears(app.navigationBars["web-page"], "the last question")
        appears(app.buttons["Open terminal"], "the way to the terminal")
        XCTAssertFalse(app.buttons["Approve"].exists)
        appears(text("Which colour?"), "what it asks")
        XCTAssertTrue(text("Teal").exists && text("Warmer, close to the logo").exists, "the choices")
        try shot("unclear")
        app.buttons["Open terminal"].tap()
        appears(any("terminal"), "the terminal")
        Thread.sleep(forTimeInterval: 3)
        try shot("unclear-terminal")
    }

    /// The simulator always says that it has a real keyboard, so the main chat takes the focus by
    /// itself and the screen's keyboard comes up as well
    private func hideKeyboard() {
        // Hidden it still exists, below the edge of the screen
        let up = { [app] in app.keyboards.firstMatch.exists && app.keyboards.firstMatch.frame.height > 100
            && app.keyboards.firstMatch.frame.minY < app.frame.maxY - 100 }
        for _ in 0..<6 where !up() { Thread.sleep(forTimeInterval: 0.5) }
        guard up() else { return }
        Thread.sleep(forTimeInterval: 1)
        app.keyboards.buttons["Hide keyboard"].firstMatch.tap()
        for _ in 0..<20 where up() { Thread.sleep(forTimeInterval: 0.5) }
        XCTAssertFalse(up(), "the keyboard stays")
    }

    /// The chat's last words, between the bar on top and the question
    private func endInSight(_ place: String) {
        let end = text("All 12 tests")
        guard end.exists else { return XCTFail("no end of the chat \(place)") }
        XCTAssertLessThanOrEqual(end.frame.maxY, any("dialogText").frame.minY, "the end of the chat lies behind the question \(place)")
        XCTAssertGreaterThanOrEqual(end.frame.minY, 60, "the end of the chat is too high \(place)")
    }

    /// All of its width on the screen
    private func inSight(_ element: XCUIElement, _ what: String) {
        XCTAssertGreaterThanOrEqual(element.frame.minX, 0, "\(what) is cut off on the left")
        XCTAssertLessThanOrEqual(element.frame.maxX, app.frame.maxX, "\(what) is cut off on the right")
    }

    private func choose(_ picker: String, _ value: String) {
        any(picker).tap()
        let choice = app.buttons[value].firstMatch
        appears(choice, value)
        choice.tap()
    }

    /// The settings of the two halves, the overview, and an app that starts in the main chat
    func testStart() throws {
        try connect("start")
        openSettings("Start")
        choose("mainSession", "api-refactor on desk")
        // The first half starts as "Sessions" with all of them
        let names = app.textFields["Sessions 1"]
        names.tap()
        names.typeText(XCUIKeyboardKey.delete.rawValue + XCUIKeyboardKey.delete.rawValue + "api-*, search-index")
        choose("Folder host 1", "desk")
        fill("Folder 1", folder.path + "/shop")
        fill("Name 2", "Side projects")
        app.swipeUp()
        fill("Sessions 2", "greeting, notes-*")
        choose("Folder host 2", "desk")
        fill("Folder 2", folder.path + "/side")
        try shot("start-settings")
        app.buttons["Done"].tap()

        appears(text("Choose a date format for the invoices"), "the first half's file")
        XCTAssertTrue(text("nightly copy").exists && text("weather-map").exists, "failed and results")
        XCTAssertTrue(text("Name the new table").exists, "what the file says beside a live session")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "line api-refactor").count, 1, "a session is there twice")
        XCTAssertEqual(any("missing New results").label, "3 more, not in this list")
        XCTAssertFalse(text("Order seeds").exists, "more than three")
        XCTAssertTrue(text("Old, from").exists, "an old file does not say so")
        XCTAssertTrue(text("No file").exists, "a missing file does not say so")
        XCTAssertTrue(any("elsewhere").label.contains("web-page"), "a waiting session in neither half")
        let (first, second) = (any("half 1").frame, any("half 2").frame)
        XCTAssertEqual(first.width, second.width, accuracy: 1)
        XCTAssertEqual(first.height, second.height, accuracy: 1)
        XCTAssertGreaterThan(second.minX, first.maxX, "not side by side")

        // A new start: straight in the chat
        app.terminate()
        app.launch()
        appears(app.navigationBars["api-refactor"], "the main session")
        appears(text("I will move the payment columns"), "its chat")
        hideKeyboard()
        XCTAssertTrue(any("message").isHittable, "the message box")
        XCTAssertEqual(any("overviewButton").label, "Overview", "no number at the button")
        try shot("start")
        any("overviewButton").tap()
        appears(app.navigationBars["Overview"], "the overview after the button")

        // Five in the first half, eleven in the second
        for (half, count) in [(1, "5"), (2, "11")] {
            let heading = any("half \(half)").descendants(matching: .any)["part Waits for you"].firstMatch
            let right = expectation(for: NSPredicate(format: "label CONTAINS %@", count), evaluatedWith: heading)
            XCTAssertEqual(XCTWaiter.wait(for: [right], timeout: 20), .completed, "half \(half): \(heading.label)")
        }
        try shot("overview")
        XCTAssertEqual(any("overviewButton").label, "Overview", "no number at the button on its page")

        let more = any("half 2").buttons["more Waits for you"]
        XCTAssertEqual(more.label, "8 more")
        more.tap()
        appears(app.buttons["Show less"], "all of them")
        try shot("overview-all")
        app.buttons["Show less"].tap()

        XCUIDevice.shared.orientation = .portrait
        Thread.sleep(forTimeInterval: 3)
        XCTAssertTrue(app.navigationBars["Overview"].exists, "turning changes the page")
        XCTAssertGreaterThan(any("half 2").frame.minY, any("half 1").frame.maxY, "not one above the other")
        inSight(any("half 1"), "the first half upright")
        try shot("overview-portrait")
        try appearance("dark")
        try shot("overview-portrait-dark")
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 3)
        inSight(any("half 1"), "the first half after turning")
        inSight(any("half 2"), "the second half after turning")
        try shot("overview-dark")
        try appearance("light")
        any("mainButton").tap()
        appears(app.navigationBars["api-refactor"], "the chat after the button")
        hideKeyboard()
    }

    /// Three columns with a long one, and six: no text over another, none outside, the width used
    /// How much work the moves are, with a long chat: MotionMeter writes it, `motion.py` reads it
    func testMotion() throws { try measure(.landscapeLeft, "flat") }
    func testUpright() throws { try measure(.portrait, "upright") }

    /// Short recordings of the side bar, and of a plain box to tell what the recording loses
    func testFilm() throws {
        try longChat("film")
        try film("box") { try phase("film box") }
        try film("long-button") { try phase("film button long") }
        try film("long-finger") { try finger("long") }
        openSession("api-refactor")
        if onScreen(any("look")) { any("listButton").tap() }
        Thread.sleep(forTimeInterval: 2)
        try film("short-button") { try phase("film button short") }
        try film("short-finger") { try finger("short") }
        try phase("end")
    }

    /// Where the chat stands while a panel is held, beside and under the files, and while reading
    func testPlaces() throws {
        try longChat("places")
        try film("long-hold") {
            try phase("finger hold")
            let middle = any("chat").frame.midX
            // Native button margins vary with column width. Measure both edges of the bar.
            let bar = app.navigationBars["library"].frame
            // Hold at the edge before releasing so the film separates drag from settling.
            let left = app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.4))
            let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.4))
            left.press(forDuration: 0.02, thenDragTo: right, withVelocity: .slow, thenHoldForDuration: 0.5)
            XCTAssertTrue(onScreen(any("look")))
            XCTAssertEqual(any("chat").frame.midX, middle + 165, accuracy: 1)
            XCTAssertEqual(app.navigationBars["library"].frame.minX, bar.minX + 330, accuracy: 1)
            XCTAssertEqual(app.navigationBars["library"].frame.maxX, bar.maxX, accuracy: 1)
            for id in ["listButton", "overviewButton", "filesButton"] {
                XCTAssertTrue(any(id).isHittable, "\(id) beside the list")
                XCTAssertGreaterThanOrEqual(any(id).frame.minX, bar.minX + 330, "\(id) under the list")
                inSight(any(id), id)
            }
            right.press(forDuration: 0.02, thenDragTo: left, withVelocity: .slow, thenHoldForDuration: 0.5)
            XCTAssertFalse(onScreen(any("look")))
            XCTAssertEqual(any("chat").frame.midX, middle, accuracy: 1)
            XCTAssertEqual(app.navigationBars["library"].frame.minX, bar.minX, accuracy: 1)
            XCTAssertEqual(app.navigationBars["library"].frame.maxX, bar.maxX, accuracy: 1)
            try phase("finger partial")
            let part = left.withOffset(CGVector(dx: 120, dy: 0))
            left.press(forDuration: 0.02, thenDragTo: part, withVelocity: .slow, thenHoldForDuration: 0.5)
            XCTAssertFalse(onScreen(any("look")))
            XCTAssertEqual(any("chat").frame.midX, middle, accuracy: 1)
            XCTAssertEqual(app.navigationBars["library"].frame.minX, bar.minX, accuracy: 1)
            XCTAssertEqual(app.navigationBars["library"].frame.maxX, bar.maxX, accuracy: 1)
        }
        // Making this page again can hide a gap that stays on the first chat
        try phase("keyboard fresh")
        checkKeyboard("fresh", times: 4, requireKeys: true)
        try shot("fresh-dismissed")
        // The film also covers the intermediate frames, before XCTest waits for idle.
        try phase("open list for overview")
        openList()
        try film("overview-list") {
            try phase("overview list")
            let left = any("listButton").frame.midX
            let middle = any("chat").frame.midX
            for _ in 0..<2 {
                any("overviewButton").tap()
                appears(app.navigationBars["Overview"], "overview beside the list")
                XCTAssertEqual(any("listButton").frame.midX, left, accuracy: 1)
                XCTAssertTrue(onScreen(any("look")))
                any("session library").tap()
                appears(app.navigationBars["library"], "chat beside the list")
                XCTAssertEqual(any("listButton").frame.midX, left, accuracy: 1)
                XCTAssertEqual(any("chat").frame.midX, middle, accuracy: 1)
            }
        }
        try phase("after overview list")
        any("listButton").tap()
        Thread.sleep(forTimeInterval: 2)
        try film("files-width") {
            try phase("files width")
            any("filesButton").tap()
            appears(any("fillFiles"), "first files opening")
            let beside = any("files").frame
            XCTAssertEqual(any("chat").frame.maxX, beside.minX, accuracy: 1)
            XCTAssertEqual(app.navigationBars["library"].frame.maxX, beside.minX, accuracy: 1)
            any("fillFiles").tap()
            XCTAssertEqual(any("files").frame.width, app.frame.width, accuracy: 1)
            any("fillFiles").tap()
            XCTAssertEqual(any("files").frame.width, beside.width, accuracy: 1)
            if app.frame.width >= 1250 {
                any("listButton").tap()
                XCTAssertTrue(onScreen(any("look")))
                any("fillFiles").tap()
                XCTAssertEqual(any("files").frame.width, app.frame.width, accuracy: 1)
                any("fillFiles").tap()
                XCTAssertTrue(onScreen(any("look")), "the list was lost behind full-screen Files")
                any("listButton").tap()
            }
            any("fillFiles").tap()
            any("closeFiles").tap()
            XCTAssertEqual(any("chat").frame.width, app.frame.width, accuracy: 1)
        }
        try film("long-scroll") {
            try phase("long scroll")
            let line = text("All 100 shelves are sorted")
            let end = line.frame.maxY
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
                .press(forDuration: 0.02, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.48)),
                       withVelocity: .slow, thenHoldForDuration: 0.3)
            appears(any("latest"), "reading earlier messages")
            let reading = line.frame.maxY
            XCTAssertGreaterThan(reading, end)
            any("listButton").tap()
            any("listButton").tap()
            XCTAssertTrue(onScreen(any("latest")), "opening the list lost the reading place")
            XCTAssertEqual(line.frame.maxY, reading, accuracy: 1)
            any("latest").tap()
            XCTAssertEqual(line.frame.maxY, end, accuracy: 1)
        }
        try phase("end")
    }

    /// Where the chat's end, the question and the box stand after the keyboard went; written down, not judged
    func testKeyboard() throws {
        try longChat("keyboard")
        var lines: [String] = []
        let look = { [self] (when: String) in
            let keyboard = app.keyboards.firstMatch
            lines.append("\(when)\tend \(text("All 100 shelves are sorted").frame.maxY)\tquestion \(any("question").frame.minY)\tbox \(any("message").frame.minY)\tkeyboard \(keyboard.exists ? "\(keyboard.frame)" : "none")")
            try lines.joined(separator: "\n").appending("\n").write(to: folder.appending(path: "shots/keyboard.txt"), atomically: true, encoding: .utf8)
        }
        try look("start")
        for part in ["before", "after"] {
            if part == "after" { try phase("move flat", within: 120) }
            for round in 1...4 {
                any("message").tap()
                Thread.sleep(forTimeInterval: 1.5)
                try look("\(part) \(round) up")
                hideKeyboard()
                Thread.sleep(forTimeInterval: 1.5)
                try look("\(part) \(round) away 1.5 s")
                Thread.sleep(forTimeInterval: 4.5)
                try look("\(part) \(round) away 6 s")
                try shot("\(part)-\(round)")
            }
        }
        try phase("end")
    }

    private func longChat(_ part: String) throws {
        app.launchEnvironment["TMLS_MEASURE"] = folder.path()
        try connect(part)
        openSession("library")
        appears(text("All 100 shelves are sorted"), "the end of the long chat")
        appears(app.buttons["Approve"], "the question")
        if onScreen(any("look")) { any("listButton").tap() }
        hideKeyboard()
        Thread.sleep(forTimeInterval: 2)
        try shot("chat")
    }

    private func measure(_ way: UIDeviceOrientation, _ name: String) throws {
        try longChat("motion-\(name)")
        XCUIDevice.shared.orientation = way
        Thread.sleep(forTimeInterval: 3)
        try phase("move \(name)", within: 120)
        try phase("finger \(name)")
        // On plain text: upright a block of code stands at the usual height, and scrolls itself
        let height = name == "upright" ? 0.31 : 0.4
        for _ in 0..<3 {
            slide(from: 0.3, to: 0.75, at: height)
            slide(from: 0.7, to: 0.25, at: height)
        }
        for _ in 0..<3 {
            slide(from: 0.8, to: 0.35, at: height)
            XCTAssertTrue(onScreen(any("closeFiles")), "no files after the slide \(name)")
            slide(from: 0.3, to: 0.85, at: height)
            XCTAssertFalse(onScreen(any("closeFiles")), "files still open \(name)")
        }
        XCTAssertFalse(onScreen(any("look")), "the list is still open \(name)")
        try phase("keyboard \(name)")
        try shot("after-\(name)")
        checkKeyboard(name, times: 2)
        try phase("card \(name)")
        app.buttons["Approve"].tap()
        XCTAssertTrue(app.buttons["Approve"].waitForNonExistence(timeout: 20), "the answer")
        Thread.sleep(forTimeInterval: 2)
        any("message").tap()
        any("message").typeText("Ask me")
        app.buttons["Send"].tap()
        hideKeyboard()
        appears(app.buttons["Approve"], "the question again", within: 40)
        Thread.sleep(forTimeInterval: 2)
        try phase("end")
    }

    private func checkKeyboard(_ name: String, times: Int, requireKeys: Bool = false) {
        let reference = text("All 100 shelves are sorted")
        XCTAssertTrue(reference.exists)
        let endY = reference.frame.maxY
        let messageY = any("message").frame.maxY
        let questionY = any("question").frame.minY
        for attempt in 1...times {
            any("message").tap()
            Thread.sleep(forTimeInterval: 1.5)
            if requireKeys {
                let keys = app.keyboards.firstMatch
                XCTAssertTrue(keys.exists && keys.frame.intersection(app.frame).height > 100,
                              "no software keyboard \(name) \(attempt)")
                XCTAssertLessThan(any("message").frame.maxY, messageY - 100, "box did not rise \(name) \(attempt)")
            }
            hideKeyboard()
            Thread.sleep(forTimeInterval: 1.5)
            XCTAssertEqual(reference.frame.maxY, endY, accuracy: 1, "chat moved after keyboard dismissal \(name) \(attempt)")
            XCTAssertEqual(any("message").frame.maxY, messageY, accuracy: 1, "gap under the message box \(name) \(attempt)")
            XCTAssertEqual(any("question").frame.minY, questionY, accuracy: 1, "question moved \(name) \(attempt)")
            XCTAssertLessThanOrEqual(reference.frame.maxY, any("question").frame.minY, "chat behind question \(name) \(attempt)")
        }
    }

    private func finger(_ name: String) throws {
        try phase("film finger \(name)")
        for _ in 0..<2 {
            slide(from: 0.3, to: 0.75)
            slide(from: 0.7, to: 0.25)
        }
        // Selecting the next session also opens and closes the list, by button.
        try phase("between films \(name)")
    }

    /// A recording of its own, `shots/film-NAME.mp4`, which ui-test.sh makes
    private func film(_ name: String, _ moves: () throws -> Void) throws {
        try name.write(to: folder.appending(path: "film-on"), atomically: true, encoding: .utf8)
        for _ in 0..<150 where read("film-state") != "on \(name)\n" { Thread.sleep(forTimeInterval: 0.2) }
        try moves()
        try name.write(to: folder.appending(path: "film-off"), atomically: true, encoding: .utf8)
        for _ in 0..<150 where read("film-state") != "off \(name)\n" { Thread.sleep(forTimeInterval: 0.2) }
        XCTAssertEqual(read("film-state"), "off \(name)\n", "no recording")
    }

    /// Tells the app's meter what happens now, and waits until it has done its part
    private func phase(_ name: String, within seconds: Int = 20) throws {
        try name.write(to: folder.appending(path: "measure-phase"), atomically: true, encoding: .utf8)
        for _ in 0..<(seconds * 5) where read("measure-done") != name { Thread.sleep(forTimeInterval: 0.2) }
        XCTAssertEqual(read("measure-done"), name, "the meter does not answer")
    }

    /// The head of the list while it scrolls, computers that are folded, a message while Claude works
    func testList() throws {
        try connect("list")
        openList()
        app.buttons["All"].firstMatch.tap()
        appears(any("session orchard"), "all sessions")
        let scroll = { (from: Double, to: Double) in
            self.app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: from))
                .press(forDuration: 0.02, thenDragTo: self.app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: to)))
            Thread.sleep(forTimeInterval: 1.5)
        }
        for look in ["light", "dark"] {
            try appearance(look)
            try shot("top-\(look)")
            scroll(0.8, 0.55)
            try shot("scrolled-\(look)")
            scroll(0.8, 0.3)
            try shot("far-\(look)")
            XCTAssertFalse(onScreen(any("tabs")), "the tabs do not scroll away")
            XCTAssertTrue(onScreen(app.searchFields.firstMatch), "the search went away too")
            for _ in 0..<3 { scroll(0.4, 0.9) }
            XCTAssertTrue(onScreen(any("tabs")), "the tabs do not come back")
        }
        try appearance("light")

        any("fold desk").tap()
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertFalse(any("session api-refactor").exists, "folded away")
        XCTAssertTrue(onScreen(any("session greeting")), "the other computer")
        XCTAssertTrue(onScreen(any("folded waits")), "that a session waits there")
        try shot("folded")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Waiting'")).firstMatch.tap()
        appears(any("session api-refactor"), "what waits, also on a folded computer")
        app.buttons["All"].firstMatch.tap()
        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText("api-")
        appears(any("session api-refactor"), "the search finds it")
        search.buttons.firstMatch.tap()
        hideKeyboard()
        app.terminate()
        app.launch()
        openList()
        app.buttons["All"].firstMatch.tap()
        appears(any("session greeting"), "the list after a new start")
        XCTAssertFalse(any("session api-refactor").exists, "still folded after a new start")
        any("fold desk").tap()
        appears(any("session api-refactor"), "unfolded")
        try shot("unfolded")

        openSession("search-index")
        any("message").tap()
        any("message").typeText("Also the drawings")
        app.buttons["Send"].tap()
        appears(text("I read that while I work."), "Claude's answer in the middle of its work", within: 30)
        hideKeyboard()
        Thread.sleep(forTimeInterval: 2)
        XCTAssertFalse(any("outgoing").exists, "it still waits")
        try shot("while-working")
    }

    /// Whether the app lives on behind Safari: as it was, after a new start, after a start by a link
    func testAway() throws {
        try connect("away")
        var ended: [String] = []
        for way in ["first", "new start", "start by link"] {
            if way != "first" { app.terminate() }
            if way == "new start" { app.launch() }
            if way == "start by link" { XCUIDevice.shared.system.open(URL(string: "tmls://session/desk/api-refactor")!) }
            if way == "start by link" { opens("api-refactor", way) } else { openSession("api-refactor") }
            for time in 1...3 {
                XCUIDevice.shared.system.open(URL(string: "http://127.0.0.1:8099/links.html")!)
                for _ in 0..<25 where app.state != .notRunning { Thread.sleep(forTimeInterval: 1) }
                print("AWAY \(way) \(time): state \(app.state.rawValue)")
                if app.state == .notRunning { ended.append("\(way) \(time)") }
                app.activate()
                Thread.sleep(forTimeInterval: 3)
            }
        }
        XCTAssertEqual(ended, [], "the app ended behind Safari")
    }

    /// On a busy Mac the first connection can fail; then the notice offers another try
    private func opens(_ name: String, _ what: String) {
        let again = app.alerts["Session not opened"].buttons["Try Again"]
        for _ in 0..<60 where !app.navigationBars[name].exists {
            if again.exists { print("another try: \(what)"); again.tap() }
            Thread.sleep(forTimeInterval: 2)
        }
        appears(app.navigationBars[name], what)
    }

    /// Links from outside: they open a chat, and only that
    func testLink() throws {
        try connect("link")
        // Safari's own first start takes a busy Mac's whole time, and iPadOS ends apps that wait too long
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        XCUIDevice.shared.system.open(URL(string: "http://127.0.0.1:8099/links.html")!)
        appears(safari.links["greeting"], "the page", within: 90)
        app.activate()
        let notice = app.alerts["Session not opened"]
        let follow = { (link: String) in XCUIDevice.shared.system.open(URL(string: link)!) }
        let refused = { (link: String, why: String) in
            follow(link)
            self.appears(notice, why)
            XCTAssertTrue(notice.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", why)).firstMatch.exists, why)
            try self.shot("no-\(why.filter(\.isLetter))")
            notice.buttons["OK"].tap()
            XCTAssertTrue(notice.waitForNonExistence(timeout: 5), "the notice stays")
        }

        follow("tmls://session/desk/api-refactor")
        appears(app.navigationBars["api-refactor"], "the session of the link")
        appears(any("dialogText"), "its question")
        try shot("open")
        // The computer's name in any case; a second link while a chat is open
        follow("tmls://session/LAPTOP/notes-cli")
        appears(app.navigationBars["notes-cli"], "the next session")

        try refused("tmls://session/desk/nothing-here", "no session")
        // It runs, but on the other computer
        try refused("tmls://session/desk/greeting", "no session")
        try refused("tmls://session/shed/greeting", "no computer")
        for bad in ["tmls://session/desk", "tmls://session/desk/a/b", "tmls://send/desk/api-refactor", "tmls://session/desk/api-refactor?text=yes"] {
            try refused(bad, "does not name")
        }
        XCTAssertTrue(app.navigationBars["notes-cli"].exists, "a refused link changed the session")

        // What is typed into a sheet is not lost: the link waits for its end
        openList()
        any("newSession").tap()
        appears(app.buttons["Cancel"], "the sheet")
        follow("tmls://session/laptop/greeting")
        Thread.sleep(forTimeInterval: 3)
        XCTAssertTrue(app.buttons["Cancel"].exists, "the link closed the sheet")
        app.buttons["Cancel"].firstMatch.tap()
        appears(app.navigationBars["greeting"], "the session after the sheet")

        // The app is not running
        app.terminate()
        follow("tmls://session/desk/api-refactor")
        opens("api-refactor", "the session after a start by a link")
        // Nothing was answered or typed by all this
        appears(any("dialogText"), "the question, still open")
        XCTAssertTrue(app.buttons["Approve"].exists, "it was answered")
        XCTAssertNotEqual(any("message").value as? String, "yes")

        // From a page in Safari
        follow("http://127.0.0.1:8099/links.html")
        appears(safari.links["greeting"], "the page", within: 60)
        safari.links["greeting"].tap()
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for _ in 0..<20 where app.state != .runningForeground {
            for button in [safari.buttons["Open"].firstMatch, board.buttons["Open"].firstMatch] where button.exists { button.tap() }
            Thread.sleep(forTimeInterval: 1)
        }
        opens("greeting", "the session of the link in Safari")
        try shot("from-safari")
    }

    /// When each message was written, and where one ends and the next begins
    func testTimes() throws {
        try connect("times")
        openSession("garden")
        appears(text("The rain has begun"), "the last answer")
        hideKeyboard()
        if onScreen(any("look")) { any("listButton").tap() }
        let times = app.staticTexts.matching(identifier: "time")
        // Two from the user, seven answers
        XCTAssertEqual(times.count, 9, "one time for each message")
        // Shortly after midnight there are three
        XCTAssertGreaterThanOrEqual(app.staticTexts.matching(identifier: "day").count, 2, "a line where the day changes")
        for (look, size) in [("light", "large"), ("dark", "large"), ("light", "accessibility-extra-extra-extra-large")] {
            try appearance("size-\(size)")
            try appearance(look)
            Thread.sleep(forTimeInterval: 1)
            try shot("\(size == "large" ? look : "largest")-end")
            for _ in 0..<(size == "large" ? 2 : 5) { app.swipeDown(velocity: .fast) }
            Thread.sleep(forTimeInterval: 1)
            try shot("\(size == "large" ? look : "largest")-top")
            for _ in 0..<(size == "large" ? 3 : 6) { app.swipeUp(velocity: .fast) }
            Thread.sleep(forTimeInterval: 2)
            XCTAssertFalse(any("latest").exists, "Latest at the end, \(look), \(size)")
        }
        try appearance("size-large")
        // An answer that is being written: its first words stay where they are when its time comes
        any("message").tap()
        any("message").typeText("Is it warm?")
        app.buttons["Send"].tap()
        hideKeyboard()
        appears(text("Noted."), "the answer", within: 40)
        Thread.sleep(forTimeInterval: 2)
        XCTAssertEqual(times.count, 11, "the two new ones have a time")
        try shot("answered")
    }

    func testTables() throws {
        try connect("tables")
        openSession("garden")
        appears(text("Pond"), "the last row")
        hideKeyboard()
        if onScreen(any("look")) { any("listButton").tap() }
        for size in ["large", "accessibility-extra-extra-extra-large"] {
            if size != "large" { try appearance("size-\(size)") }
            for way in [UIDeviceOrientation.landscapeLeft, .portrait] {
                XCUIDevice.shared.orientation = way
                Thread.sleep(forTimeInterval: 3)
                let name = (size == "large" ? "normal" : "largest") + (way == .portrait ? "-upright" : "-flat")
                let tables = app.descendants(matching: .any).matching(identifier: "table")
                XCTAssertEqual(tables.count, 2, name)
                for at in 0..<2 { try check(tables.element(boundBy: at), columns: at == 0 ? 6 : 3, "\(name), table \(at + 1)") }
                try shot("\(name)-end")
                app.swipeDown()
                Thread.sleep(forTimeInterval: 1)
                try shot("\(name)-middle")
                for _ in 0..<(size == "large" ? 2 : 6) { app.swipeDown(velocity: .fast) }
                Thread.sleep(forTimeInterval: 1)
                try shot("\(name)-top")
                for _ in 0..<(size == "large" ? 3 : 8) { app.swipeUp(velocity: .fast) }
            }
        }
    }

    private func check(_ table: XCUIElement, columns: Int, _ name: String) throws {
        let whole = try table.snapshot()
        func texts(_ element: XCUIElementSnapshot) -> [XCUIElementSnapshot] {
            element.elementType == .staticText ? [element] : element.children.flatMap(texts)
        }
        let cells = texts(whole).filter { !$0.label.isEmpty }
        XCTAssertGreaterThanOrEqual(cells.count, columns == 3 ? 48 : 24, "\(name): cells")
        for (at, cell) in cells.enumerated() {
            for other in cells[(at + 1)...] {
                let both = cell.frame.intersection(other.frame)
                XCTAssertFalse(!both.isNull && both.width > 1 && both.height > 1, "\(name): \"\(cell.label)\" is over \"\(other.label)\"")
            }
            XCTAssertTrue(cell.frame.minY >= whole.frame.minY - 1 && cell.frame.maxY <= whole.frame.maxY + 1, "\(name): \"\(cell.label)\" is cut")
        }
        guard columns == 3 else { return }
        XCTAssertLessThanOrEqual(cells.map(\.frame.maxX).max() ?? .infinity, whole.frame.maxX + 1, "\(name): not whole without a push to the side")
        let advice = cells.first { $0.label == "My advice" }?.frame.maxX ?? 0
        XCTAssertGreaterThan(advice, whole.frame.maxX - whole.frame.width * 0.2, "\(name): the right part is empty")
    }

    /// Written while the host is away, still there after the app ended, sent once when it is back
    func testSaved() throws {
        try connect("saved")
        startInMainChat()
        openSession("notes-cli")
        appears(text("It writes three formats"), "the reply with a list")
        try shot("markdown")
        try tell("away")
        appears(text("Offline, trying again"), "the host is away", within: 40)
        let message = any("message")
        message.tap()
        message.typeText("Add a yaml export")
        app.buttons["Send"].tap()
        appears(text("Goes out when the host is connected again"), "the saved message")
        try shot("saved")
        app.terminate()
        try tell("back")
        app.launch()
        openSession("notes-cli")
        appears(text("You wrote 17 characters"), "the reply to the saved message", within: 40)
        Thread.sleep(forTimeInterval: 8)
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'You wrote 17'")).count, 1, "sent twice")
        XCTAssertFalse(app.buttons["Send now"].exists, "it still waits")
        try shot("saved-sent")
    }

    /// ui-test.sh sees the file, does it and answers
    private func tell(_ what: String) throws {
        try "x".write(to: folder.appending(path: what), atomically: true, encoding: .utf8)
        for _ in 0..<150 where read("\(what)-done") == nil { Thread.sleep(forTimeInterval: 0.1) }
        XCTAssertNotNil(read("\(what)-done"), "\(what) was not done")
    }

    private func waitUntilGone(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForNonExistence(timeout: 15), "\(element) stays")
    }

    /// Typing, the key row, turning, a dropped connection and the return to the app
    func testTerminal() throws {
        try connect("terminal")
        openSession("demo")
        waitUntilGone(app.staticTexts["Connecting…"])
        appears(app.keyboards.firstMatch, "the keyboard")
        Thread.sleep(forTimeInterval: 2)
        try shot("terminal")
        let landscape = run("stty size", "landscape")

        // The key row, from the left esc, ctrl, tab … and from the right two switches and the
        // arrows; then Ctrl with D from the keyboard
        let row = app.buttons["esc"].frame.midY
        let keys = app.buttons.allElementsBoundByIndex.filter { abs($0.frame.midY - row) < 4 }
            .sorted { $0.frame.minX < $1.frame.minX }
        app.typeText("cat -v > \(folder.path())/keys\n")
        app.buttons["esc"].tap()
        keys[2].tap()
        for fromRight in [4, 5, 6, 3] { keys[keys.count - fromRight].tap() }
        app.typeText("x\n")
        app.buttons["ctrl"].tap()
        app.typeText("d")
        XCTAssertEqual(run("echo done", "after-keys"), "done\n")
        XCTAssertEqual(read("keys"), "^[\t^[[A^[[B^[[D^[[Cx\n")

        // Check the remote grid as well as the local frame, with the list out of the way.
        if onScreen(any("look")) { any("listButton").tap() }
        Thread.sleep(forTimeInterval: 1)
        let full = run("stty size", "full-grid")
        let fullWidth = any("terminal").frame.width
        any("filesButton").tap()
        appears(any("closeFiles"), "files beside the terminal")
        Thread.sleep(forTimeInterval: 1)
        let narrow = run("stty size", "narrow-grid")
        XCTAssertLessThan(any("terminal").frame.width, fullWidth)
        let fullColumns = Int(full.split(whereSeparator: { $0.isWhitespace }).last.map(String.init) ?? "")
        let narrowColumns = Int(narrow.split(whereSeparator: { $0.isWhitespace }).last.map(String.init) ?? "")
        XCTAssertLessThan(try XCTUnwrap(narrowColumns), try XCTUnwrap(fullColumns))
        any("closeFiles").tap()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(run("stty size", "restored-grid"), full)
        XCTAssertEqual(any("terminal").frame.width, fullWidth, accuracy: 1)

        // Count actual tty notifications separately for opening and closing. Wait for
        // the listener before touching the screen, then use Return to finish it.
        let log = "shots/grid-changes.txt"
        let listen = "import select, signal; signal.signal(signal.SIGWINCH, lambda *_: print(1)); print(0); select.select([0], [], [], 120); input()"
        app.typeText("python3 -u -c '\(listen)' > \(folder.path())/\(log)\n")
        for _ in 0..<100 where read(log) != "0\n" { Thread.sleep(forTimeInterval: 0.1) }
        XCTAssertEqual(read(log), "0\n")
        let left = app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.3))
        let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.3))
        var previous = 0
        for (from, to) in [(right, left), (left, right)] {
            from.press(forDuration: 0.02, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.2)
            Thread.sleep(forTimeInterval: 2)
            let changes = (read(log) ?? "").split(separator: "\n").filter { $0 == "1" }.count
            XCTAssertTrue((1...2).contains(changes - previous), "\(changes - previous) resizes in one drag")
            previous = changes
        }
        app.typeText("\n")
        XCTAssertEqual(run("stty size", "drag-grid"), full)

        // How many new sizes a program on the host gets while the keyboard goes and comes, twice.
        // Written down, not judged: each one makes it draw anew, also in another window on the same session.
        try """
        import signal, time
        sizes = []
        signal.signal(signal.SIGWINCH, lambda *a: sizes.append(time.time()))
        end = time.time() + 45
        while time.time() < end:
            time.sleep(0.01)
        print(len(sizes), *(round(b - a, 2) for a, b in zip(sizes, sizes[1:])))
        """.write(to: folder.appending(path: "sizes.py"), atomically: true, encoding: .utf8)
        app.typeText("python3 \(folder.path())/sizes.py > \(folder.path())/shots/terminal-sizes.txt\n")
        Thread.sleep(forTimeInterval: 3)
        for _ in 0..<2 {
            hideKeyboard()
            Thread.sleep(forTimeInterval: 2)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
            Thread.sleep(forTimeInterval: 2)
        }
        for _ in 0..<600 where (read("shots/terminal-sizes.txt") ?? "").isEmpty { Thread.sleep(forTimeInterval: 0.1) }

        XCUIDevice.shared.orientation = .portrait
        Thread.sleep(forTimeInterval: 3)
        XCTAssertNotEqual(run("stty size", "portrait"), landscape)
        try shot("terminal-portrait")

        // ui-test.sh sees the file and kills the connections to desk
        try "x".write(to: folder.appending(path: "drop"), atomically: true, encoding: .utf8)
        for _ in 0..<100 where read("dropped") == nil { Thread.sleep(forTimeInterval: 0.1) }
        Thread.sleep(forTimeInterval: 4)
        XCTAssertEqual(run("echo back", "after-drop"), "back\n")

        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 8)
        app.activate()
        Thread.sleep(forTimeInterval: 5)
        XCTAssertEqual(run("echo here", "after-return"), "here\n")
        try shot("after-return")
    }
}
