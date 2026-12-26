import SwiftUI

/// When each frame came and how long the main thread worked for it. Asleep unless the app was
/// started with TMLS_MEASURE, which only a computer with developer rights on the iPad can do: a
/// folder in the simulator, anything on an iPad, which writes `tmp/motion.tsv` every few seconds.
/// The Macs that run the simulator are so busy that the clock says little there; the main thread's
/// own time does not count what others do. It writes names of moves, never what is on the screen.
///
/// `measure-phase` names what happens now. "move …" and "film button …" make the app's own moves
/// here, as its buttons make them; "film box" moves a plain box; "end" writes the last lines. Out: `shots/motion.tsv` with `frame CLOCK CPU`,
/// `event CLOCK NAME` and `phase CLOCK NAME`, all in milliseconds.
@MainActor final class MotionMeter: NSObject {
    private static var one: MotionMeter?

    // Count recognizer callbacks and actual SwiftUI writes without formatting a line per sample.
    private var panStart = 0.0
    private var samples = 0
    private var updates = 0

    static func panSample(changed: Bool) {
        guard let meter = one else { return }
        if meter.samples == 0 { meter.panStart = meter.clock }
        meter.samples += 1
        if changed { meter.updates += 1 }
    }

    static func panEnded(_ panel: SidePanel) {
        guard let meter = one, meter.samples > 0 else { return }
        let name = panel == .list ? "list" : "files"
        let time = String(format: "event\t%.2f\tpan \(name) %.2f", meter.clock, meter.panStart)
        meter.lines.append(time + " \(meter.samples) \(meter.updates)")
        meter.samples = 0
        meter.updates = 0
    }

    static func scrolling() {
        guard let meter = one else { return }
        meter.lines.append(String(format: "event\t%.2f\tchat scroll", meter.clock))
    }

    /// Count changes to the actual scroll view's width independently of the panel offset.
    static func chatWidthChanged() {
        guard let meter = one else { return }
        meter.lines.append(String(format: "event\t%.2f\tchat width", meter.clock))
    }

    static func start(_ window: WindowModel) {
        guard one == nil, let folder = ProcessInfo.processInfo.environment["TMLS_MEASURE"] else { return }
        #if targetEnvironment(simulator)
        let meter = MotionMeter(window, URL(filePath: folder))
        #else
        let meter = MotionMeter(window, nil)
        #endif
        one = meter
        Task { await meter.follow() }
    }

    private let window: WindowModel
    /// Where the test and the app talk; none on an iPad
    private let folder: URL?
    private var lines: [String] = []
    private var last: [String: String] = [:]
    private var keyboard = "hidden"

    private init(_ window: WindowModel, _ folder: URL?) {
        (self.window, self.folder) = (window, folder)
        super.init()
        let link = CADisplayLink(target: self, selector: #selector(tick))
        // As fast as the screen can
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        NotificationCenter.default.addObserver(forName: UIResponder.keyboardDidChangeFrameNotification,
                                               object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let screen = note.object as? UIScreen,
                      let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
                let height = screen.bounds.intersection(end).height
                self.lines.append(String(format: "event\t%.2f\tkeyboard frame %.0f", self.clock, Double(height)))
            }
        }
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
                            ("width", window.filesFill ? "full" : "normal"),
                            ("keyboard inset", window.compactKeyboardFor == nil ? "system" : "compact ignored"),
                            ("page", window.open == nil ? "overview" : "chat"), ("file", window.stops.isEmpty ? "closes" : "opens"),
                            ("card", asks ? "comes" : "goes"), ("keyboard", keyboard)] where last[what] != now {
            if last[what] != nil { lines.append(String(format: "event\t%.2f\t", clock) + "\(what) \(now)") }
            last[what] = now
        }
    }

    private func write() {
        let place = folder?.appending(path: "shots/motion.tsv") ?? URL.temporaryDirectory.appending(path: "motion.tsv")
        let lines = lines
        // Not on the main thread, which is what is measured
        Task.detached { try? (lines.joined(separator: "\n") + "\n").write(to: place, atomically: true, encoding: .utf8) }
    }

    private func follow() async {
        guard let folder else {
            while true {
                try? await Task.sleep(for: .seconds(5))
                write()
            }
        }
        var phase = ""
        while phase != "end" {
            try? await Task.sleep(for: .milliseconds(200))
            guard let now = try? String(contentsOf: folder.appending(path: "measure-phase"), encoding: .utf8), now != phase else { continue }
            phase = now
            lines.append(String(format: "phase\t%.2f\t", clock) + phase)
            if phase.hasPrefix("move") { await moves() }
            if phase.hasPrefix("film button") { await list(3, rest: 700) }
            if phase.hasPrefix("film box") { await box() }
            write()
            try? phase.write(to: folder.appending(path: "measure-done"), atomically: true, encoding: .utf8)
        }
    }

    private func list(_ times: Int, rest: Int) async {
        for _ in 0..<times {
            for shows in [true, false] {
                withAnimation(.snappy(duration: 0.3)) { window.showsList = shows }
                try? await Task.sleep(for: .milliseconds(rest))
            }
        }
    }

    /// The system moves it, without any work of the app: what is not smooth here is the recording's
    private func box() async {
        guard let view = UIApplication.shared.connectedScenes.lazy.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return }
        let box = CALayer()
        box.backgroundColor = UIColor.systemRed.cgColor
        box.frame = CGRect(x: 40, y: 200, width: 120, height: 120)
        box.zPosition = 1000
        view.layer.addSublayer(box)
        let way = CABasicAnimation(keyPath: "position.x")
        (way.fromValue, way.toValue, way.duration) = (100, view.bounds.width - 100, 2)
        (way.autoreverses, way.repeatCount, way.isRemovedOnCompletion) = (true, .infinity, false)
        box.add(way, forKey: "way")
        try? await Task.sleep(for: .seconds(6))
        box.removeFromSuperlayer()
    }

    /// Each move is over before the next one begins
    private func moves() async {
        let chat = window.open
        let rest = { try? await Task.sleep(for: .milliseconds(1100)) }
        let panel = Animation.snappy(duration: 0.3)
        await list(5, rest: 1100)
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
