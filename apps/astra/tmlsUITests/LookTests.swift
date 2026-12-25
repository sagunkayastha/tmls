import XCTest

/// The real app in the simulator against two throwaway hosts on the same Mac, which `ui-test.sh`
/// starts: made-up Claudes and a shell. Files in the shared folder are how the two sides talk.
@MainActor
final class LookTests: XCTestCase {
    private let environment = ProcessInfo.processInfo.environment
    private lazy var folder = URL(filePath: environment["TMLS_FOLDER"] ?? "/tmp/astra-ui")
    private let app = XCUIApplication()
    private var shots = 0
    private var finishedTrust = false

    override func tearDown() async throws {
        guard finishedTrust, (testRun?.failureCount ?? 0) > 0,
              !app.alerts.firstMatch.exists, !app.staticTexts["publicKey"].exists else { return }
        try XCUIScreen.main.screenshot().pngRepresentation
            .write(to: folder.appending(path: "shots/failed.png"))
    }

    private func shot(_ name: String) throws {
        guard ["today", "transcript", "Board", "Focus", "question", "question-dark"].contains(name) else { return }
        shots += 1
        try XCUIScreen.main.screenshot().pngRepresentation
            .write(to: folder.appending(path: "shots/\(String(format: "%02d", shots))-\(name).png"))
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
        try "x".write(to: folder.appending(path: name), atomically: true, encoding: .utf8)
        for _ in 0..<150 where read("\(name)-set") == nil { Thread.sleep(forTimeInterval: 0.1) }
        XCTAssertNotNil(read("\(name)-set"), "the simulator is not \(name)")
        Thread.sleep(forTimeInterval: 2)
    }

    private func openSession(_ name: String) {
        let row = any("session \(name)")
        appears(row, "open sidebar row \(name)")
        row.tap()
        appears(app.navigationBars[name], "\(name) open")
    }

    /// `more` goes into the port field, which holds 22: the result is the same wherever the cursor is
    private func addHost(_ name: String, port more: String, day: String? = nil) {
        any("addHost").tap()
        fill("Name", name)
        fill("Host", "127.0.0.1")
        fill("Port", more)
        fill("User", environment["TMLS_USER"]!)
        if let day { fill("Day folder", day) }
        app.buttons["Save"].tap()
        appears(any("addHost"), "the list of hosts")
    }

    func testLookA() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()

        appears(app.buttons["Add a host"], "the first start")
        app.buttons["Add a host"].tap()
        let key = app.staticTexts["publicKey"]
        appears(key, "the key")
        try (key.label + "\n").write(to: folder.appending(path: "authorized_keys"), atomically: true, encoding: .utf8)
        addHost("desk", port: "22", day: folder.path + "/day")
        addHost("laptop", port: "222")

        app.buttons["Done"].tap()

        // The fingerprints are the hosts', and nothing goes on without a yes
        let trust = app.buttons["Trust this host"]
        appears(trust, "the question about desk")
        XCTAssertTrue(text(environment["TMLS_DESK"]!).exists, "another fingerprint")
        XCTAssertFalse(any("session api-refactor").exists)

        trust.tap()
        appears(text(environment["TMLS_LAPTOP"]!), "the question about laptop")
        trust.tap()

        waitUntilGone(trust)
        finishedTrust = true
        appears(any("today"), "Inbox sidebar")
        appears(any("session api-refactor"), "first session on desk", within: 45)
        appears(any("session greeting"), "first session on laptop", within: 45)
        for name in ["search-index", "demo", "notes-cli", "web-page"] {
            appears(any("session \(name)"), "sidebar row \(name)")
        }
        appears(text("Choose a date format for the invoices"), "the day from the host's files")
        XCTAssertTrue(text("nightly copy").exists && text("weather-map").exists, "failed and results")
        XCTAssertFalse(text("Put aside").exists || text("Order seeds").exists, "more than three")
        XCTAssertTrue(text("Old, from").exists, "an old file does not say so")
        try "start".write(to: folder.appending(path: "tour"), atomically: true, encoding: .utf8)
        appears(any("astraLayout"), "layout picker")
        Thread.sleep(forTimeInterval: 1)
        try shot("today")
        // A question, its whole command, a message that waits, the answer
        openSession("api-refactor")
        appears(text("I will move the payment columns"), "the chat")
        appears(any("showQuestion"), "review request")
        XCTAssertFalse(app.buttons["Approve"].exists)
        Thread.sleep(forTimeInterval: 0.5)
        try shot("transcript")
        any("showQuestion").tap()
        let command = any("dialogText")
        appears(command, "the command")
        appears(text("make migrate ENV=staging \\\n  && make check ENV=staging"), "all of the command")
        appears(app.buttons["Approve"], "review controls")
        Thread.sleep(forTimeInterval: 0.5)
        try shot("question")
        try "stop".write(to: folder.appending(path: "tour-end"), atomically: true, encoding: .utf8)
        try appearance("dark")
        try shot("question-dark")
        try appearance("light")
        let previous = app.buttons["Your last prompt"]
        appears(previous, "prompt context in review")
        previous.tap()
        appears(text("Make payments a table of their own"), "original request")
        previous.tap()
        app.buttons["Close"].tap()
        waitUntilGone(command)
        any("astraHome").tap()
        appears(any("openWaiting"), "back to inbox")
        for layout in ["Board", "Focus", "Split"] {
            any("astraLayout").tap()
            appears(app.buttons[layout], layout)
            app.buttons[layout].tap()
            if layout == "Split" {
                appears(any("session api-refactor"), "sidebar restored")
            } else {
                appears(any("reviewQuestion"), "one question")
                if layout == "Board" {
                    appears(any("tile api-refactor"), "board tile")
                } else {
                    XCTAssertFalse(any("tile api-refactor").exists)
                }
                XCTAssertFalse(app.buttons["Approve"].exists)
                Thread.sleep(forTimeInterval: 1)
                try shot(layout)
                if layout == "Focus" {
                    appears(any("skipQuestion"), "next without sending")
                    let destination = any("focusDestination")
                    appears(destination, "question destination")
                    let before = destination.label
                    any("skipQuestion").tap()
                    let changed = NSPredicate(format: "label != %@", before)
                    let switched = XCTNSPredicateExpectation(predicate: changed, object: destination)
                    XCTAssertEqual(XCTWaiter.wait(for: [switched], timeout: 4), .completed)
                    XCTAssertFalse(app.buttons["Approve"].exists)
                    let selectedName = destination.label
                    any("reviewQuestion").tap()
                    appears(any("astraHome"), "focused detail")
                    any("astraHome").tap()
                    appears(any("reviewQuestion"), "back to focus")
                    XCTAssertEqual(any("focusDestination").label, selectedName, "Focus lost the selected question")
                }
            }
        }

        openSession("api-refactor")
        appears(any("showQuestion"), "request still pending")
        any("promptHistory").tap()
        let prompt = any("promptEntry")
        appears(prompt, "prompt history")
        prompt.tap()
        waitUntilGone(prompt)
        let message = any("message")
        message.tap()
        message.typeText("Then tell me how long it took")
        let scope = any("sessionFilter")
        appears(scope, "sidebar filters")
        scope.buttons["Drafts"].tap()
        appears(any("session api-refactor"), "session with draft")
        XCTAssertFalse(any("session demo").exists)
        scope.buttons["All"].tap()
        app.buttons["Send"].tap()
        appears(text("Goes out after the answer"), "the queued message")
        // The keyboard must yield to the full review sheet.
        if !app.buttons["Approve"].exists {
            any("showQuestion").tap()
            appears(app.buttons["Approve"], "the answers after Show")
        }
        XCTAssertGreaterThan(any("dialogText").frame.height, 60, "Approve without a readable command")
        XCTAssertTrue(text("make migrate ENV=staging").isHittable, "the command is not in sight")
        app.buttons["Approve"].tap()
        appears(text("Approved"), "the confirmation")
        appears(text("That worked."), "the reply")
        appears(text("You wrote 29 characters"), "the queued message has gone out", within: 30)

        // To the next question, and no
        any("nextQuestion").tap()
        appears(app.navigationBars["greeting"], "the next question")
        appears(any("showQuestion"), "edit review")
        any("showQuestion").tap()
        appears(text("Do you want to make this edit to greeting.txt?"), "the edit")
        app.buttons["Reject"].tap()
        appears(text("Interrupted"), "the rejection in the chat")

        // A question the app does not read has no Approve
        any("nextQuestion").tap()
        appears(app.navigationBars["web-page"], "the last question")
        appears(app.buttons["Open terminal"], "the way to the terminal")
        XCTAssertFalse(app.buttons["Approve"].exists)
        app.buttons["Open terminal"].tap()
        appears(any("terminal"), "the terminal")
        Thread.sleep(forTimeInterval: 3)

        any("today").tap()
        appears(app.buttons["openWaiting"], "today again")
        openSession("notes-cli")
        appears(text("It writes three formats"), "the reply with a list")

        try terminal()
    }

    private func waitUntilGone(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForNonExistence(timeout: 15), "\(element) stays")
    }

    /// Typing, the key row, turning, a dropped connection and the return to the app
    private func terminal() throws {
        openSession("demo")
        waitUntilGone(app.staticTexts["Connecting…"])
        appears(app.keyboards.firstMatch, "the keyboard")
        Thread.sleep(forTimeInterval: 2)
        continueAfterFailure = true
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

        XCUIDevice.shared.orientation = .portrait
        Thread.sleep(forTimeInterval: 3)
        XCTAssertNotEqual(run("stty size", "portrait"), landscape)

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
    }
}
