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
        shots += 1
        try XCUIScreen.main.screenshot().pngRepresentation
            .write(to: folder.appending(path: "shots/\(String(format: "%02d", shots))-\(name).png"))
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
        appears(text("Choose a date format for the invoices"), "the day from the host's files")
        XCTAssertTrue(text("nightly copy").exists && text("weather-map").exists, "failed and results")
        XCTAssertFalse(text("Put aside").exists || text("Order seeds").exists, "more than three")
        XCTAssertTrue(text("Old, from").exists, "an old file does not say so")
        try "start".write(to: folder.appending(path: "tour"), atomically: true, encoding: .utf8)
        appears(any("astraLayout"), "layout picker")
        Thread.sleep(forTimeInterval: 1)
        try shot("today")
        // No answer sent. Wait through a refresh to catch a disappearing transcript.
        openSession("api-refactor")
        appears(text("I will move the payment columns"), "the chat")
        appears(any("showQuestion"), "review request")
        XCTAssertFalse(app.buttons["Approve"].exists)
        Thread.sleep(forTimeInterval: 5.2)
        XCTAssertTrue(text("I will move the payment columns").isHittable, "the reply is off screen")
        try shot("transcript")
        any("showQuestion").tap()
        let command = any("dialogText")
        appears(command, "the command")
        appears(text("make migrate ENV=staging \\\n  && make check ENV=staging"), "all of the command")
        appears(app.buttons["Approve"], "review controls")
        Thread.sleep(forTimeInterval: 0.5)
        try shot("question")
        try "stop".write(to: folder.appending(path: "tour-end"), atomically: true, encoding: .utf8)
        XCTAssertTrue(app.frame.contains(command.frame), "command clipped by window")
        XCTAssertTrue(app.buttons["Approve"].isHittable, "answers below screen")
        app.buttons["Close"].tap()
        waitUntilGone(command)
        any("astraHome").tap()
        appears(any("openWaiting"), "back to overview")
    }

    private func waitUntilGone(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForNonExistence(timeout: 15), "Control still visible")
    }
}
