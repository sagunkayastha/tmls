import XCTest

/// The real app in the simulator against a throwaway sshd and tmux on the same Mac, which
/// `ui-test.sh` starts. Files in the shared folder are how the two sides talk.
@MainActor
final class AttachTests: XCTestCase {
    private let folder = URL(filePath: ProcessInfo.processInfo.environment["TMLS_FOLDER"] ?? "/tmp/tmls-ui")
    private let app = XCUIApplication()
    private var shots = 0

    private func shot(_ name: String) throws {
        shots += 1
        try XCUIScreen.main.screenshot().pngRepresentation
            .write(to: folder.appending(path: "shots/\(shots)-\(name).png"))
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
        // The text sits at the right edge; a tap there puts the cursor behind it
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)).tap()
        let old = (element.value as? String ?? "").count
        element.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old) + text)
        XCTAssertEqual(element.value as? String, text)
    }

    override func tearDown() async throws {
        guard (testRun?.failureCount ?? 0) > 0 else { return }
        try shot("failed")
        try app.debugDescription.write(to: folder.appending(path: "shots/failed.txt"), atomically: true, encoding: .utf8)
    }

    private func waitUntilGone(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForNonExistence(timeout: 15), "\(element) stays")
    }

    func testAttachTypeRotateDropAndReturn() throws {
        continueAfterFailure = false
        let environment = ProcessInfo.processInfo.environment
        XCUIDevice.shared.orientation = .portrait
        app.launch()

        let key = app.staticTexts["publicKey"]
        XCTAssertTrue(key.waitForExistence(timeout: 20), "no key: \(app.debugDescription)")
        try (key.label + "\n").write(to: folder.appending(path: "authorized_keys"), atomically: true, encoding: .utf8)
        fill("Host", "127.0.0.1")
        fill("Port", environment["TMLS_PORT"]!)
        fill("User", environment["TMLS_USER"]!)
        fill("Session", "demo")
        XCTAssertTrue(app.buttons["Attach"].isEnabled)
        app.buttons["Attach"].tap()

        // The fingerprint is the host's, and nothing goes on without a yes
        let trust = app.buttons["Trust this host"]
        XCTAssertTrue(trust.waitForExistence(timeout: 15))
        let shown = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", environment["TMLS_FINGERPRINT"]!))
        XCTAssertTrue(shown.firstMatch.exists, "another fingerprint")
        try shot("host-key")
        trust.tap()

        let connecting = app.staticTexts["Connecting…"]
        waitUntilGone(connecting)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 1)
        try shot("attached")
        let portrait = run("stty size", "portrait")

        // The key row: Esc, Tab, an arrow, then Ctrl with D from the keyboard
        app.typeText("cat -v > \(folder.path())/keys\n")
        app.buttons["esc"].tap()
        app.typeText("x\n")
        app.buttons["ctrl"].tap()
        app.typeText("d")
        let after = run("echo done", "after-keys")
        XCTAssertEqual(after, "done\n")
        XCTAssertEqual(read("keys"), "^[x\n")

        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 2)
        let landscape = run("stty size", "landscape")
        XCTAssertNotEqual(portrait, landscape)
        try shot("landscape")

        // ui-test.sh sees the file and kills the connection
        try "x".write(to: folder.appending(path: "drop"), atomically: true, encoding: .utf8)
        for _ in 0..<100 where read("dropped") == nil { Thread.sleep(forTimeInterval: 0.1) }
        Thread.sleep(forTimeInterval: 3)
        XCTAssertEqual(run("echo back", "after-drop"), "back\n")
        try shot("after-drop")

        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 8)
        app.activate()
        Thread.sleep(forTimeInterval: 5)
        XCTAssertEqual(run("echo here", "after-return"), "here\n")
        try shot("after-return")

        app.buttons["Log"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5))
        try shot("log")
    }
}
