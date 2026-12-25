#if targetEnvironment(simulator)
import SwiftUI

/// Only in the simulator and only when ui-test.sh asks for it (TMLS_MEASURE, a folder): when each
/// frame came and how long the main thread worked for it. The Macs that run the simulator are so
/// busy that the clock says little; the main thread's own time does not count what others do.
///
/// `measure-phase` names what happens now. "move …" makes the app's own moves here, as its buttons
/// make them; "end" writes the last lines. Out: `shots/motion.tsv` with `frame CLOCK CPU`,
/// `event CLOCK NAME` and `phase CLOCK NAME`, all in milliseconds.
@MainActor final class MotionMeter: NSObject {
    private static var one: MotionMeter?

    static func start(_ window: WindowModel) {
        guard one == nil, let folder = ProcessInfo.processInfo.environment["TMLS_MEASURE"] else { return }
        let meter = MotionMeter(window, URL(filePath: folder))
        one = meter
        Task { await meter.follow() }
    }

    private let window: WindowModel
    private let folder: URL
    private var lines: [String] = []
    private var last: [String: String] = [:]
    private var keyboard = "hidden"

    private init(_ window: WindowModel, _ folder: URL) {
        (self.window, self.folder) = (window, folder)
        super.init()
        CADisplayLink(target: self, selector: #selector(tick)).add(to: .main, forMode: .common)
        for (name, word) in [(UIResponder.keyboardWillShowNotification, "shown"), (UIResponder.keyboardWillHideNotification, "hidden")] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.keyboard = word }
            }
        }
    }

    private var clock: Double { CACurrentMediaTime() * 1000 }

    @objc private func tick() {
        let cpu = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000_000
        lines.append(String(format: "frame\t%.2f\t%.3f", clock, cpu))
        let asks = window.app.session(window.open).map { $0.asking != .nothing } ?? false
        for (what, now) in [("list", window.showsList ? "opens" : "closes"), ("files", window.showsFiles ? "opens" : "closes"),
                            ("page", window.open == nil ? "overview" : "chat"), ("file", window.stops.isEmpty ? "closes" : "opens"),
                            ("card", asks ? "comes" : "goes"), ("keyboard", keyboard)] where last[what] != now {
            if last[what] != nil { lines.append(String(format: "event\t%.2f\t", clock) + "\(what) \(now)") }
            last[what] = now
        }
    }

    private func write() {
        try? (lines.joined(separator: "\n") + "\n").write(to: folder.appending(path: "shots/motion.tsv"), atomically: true, encoding: .utf8)
    }

    private func follow() async {
        var phase = ""
        while phase != "end" {
            try? await Task.sleep(for: .milliseconds(200))
            guard let now = try? String(contentsOf: folder.appending(path: "measure-phase"), encoding: .utf8), now != phase else { continue }
            phase = now
            lines.append(String(format: "phase\t%.2f\t", clock) + phase)
            if phase.hasPrefix("move") { await moves() }
            write()
            try? phase.write(to: folder.appending(path: "measure-done"), atomically: true, encoding: .utf8)
        }
    }

    /// Each move is over before the next one begins
    private func moves() async {
        let chat = window.open
        let rest = { try? await Task.sleep(for: .milliseconds(1100)) }
        let panel = Animation.snappy(duration: 0.3)
        for _ in 0..<5 {
            withAnimation(panel) { window.showsList = true }
            await rest()
            withAnimation(panel) { window.showsList = false }
            await rest()
        }
        for _ in 0..<5 {
            withAnimation(panel) { window.showsFiles = true }
            await rest()
            withAnimation(panel) { window.closeFiles() }
            await rest()
        }
        for _ in 0..<5 {
            withAnimation(.smooth) { window.showOverview() }
            await rest()
            withAnimation(.smooth) { window.open = chat }
            await rest()
        }
        for _ in 0..<5 {
            withAnimation(panel) { window.openFile("plan.md") }
            await rest()
            withAnimation(panel) { window.closeFiles() }
            await rest()
            window.stops = []
        }
    }
}
#endif
