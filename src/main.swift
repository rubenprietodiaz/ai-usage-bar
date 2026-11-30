// Menu bar rings for Claude Code and Codex: outer arc = 5 h window, inner arc = week.
// Template images, so macOS tints them black/white by itself. Data comes from the `ai-usage` helper.
import Cocoa

let providers: [String: (tag: String, name: String)] = ["claude": ("CL", "Claude"), "codex": ("CX", "Codex")]
let configURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/ai-usage-bar/config.json")
let defaultConfig = """
{
  "providers": ["claude", "codex"],
  "refreshSeconds": 300,
  "showLabels": true,
  "show": "left"
}
"""

// Looked up next to this executable, so it works from the repo, build/ or ~/.local/bin alike.
let helper = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("ai-usage").path

func loadConfig() -> [String: Any] {  // missing or broken file -> defaults
    guard let data = try? Data(contentsOf: configURL),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
    return obj
}

func fetch(_ keys: [String]) -> [String: [Double?]] {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    p.arguments = [helper, "--json"] + keys
    let pipe = Pipe()
    p.standardOutput = pipe
    guard (try? p.run()) != nil else { return [:] }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: [Any]] else { return [:] }
    return obj.mapValues { $0.map { $0 as? Double } }
}

/// `five` / `week`: how much of each ring to fill, 0...100 (nil = unknown, track only).
func ringIcon(five: Double?, week: Double?) -> NSImage {
    let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
        let c = NSPoint(x: 9, y: 9)
        func ring(_ r: CGFloat, _ fill: Double?) {
            let track = NSBezierPath()
            track.appendArc(withCenter: c, radius: r, startAngle: 0, endAngle: 360)
            track.lineWidth = 2
            NSColor.black.withAlphaComponent(0.25).setStroke()
            track.stroke()
            guard let fill = fill, fill > 0 else { return }
            let arc = NSBezierPath()
            arc.appendArc(withCenter: c, radius: r, startAngle: 90,
                          endAngle: 90 - 360 * CGFloat(min(fill, 100)) / 100, clockwise: true)
            arc.lineWidth = 2
            arc.lineCapStyle = .round
            NSColor.black.setStroke()
            arc.stroke()
        }
        ring(7.5, five)
        ring(4.5, week)
        return true
    }
    img.isTemplate = true
    return img
}

final class Bar: NSObject {
    var items: [String: NSStatusItem] = [:]
    var keys: [String] = []
    var showUsed = false
    var timer: Timer?

    override init() {
        super.init()
        reload()
    }

    @objc func reload() {
        items.values.forEach { NSStatusBar.system.removeStatusItem($0) }
        items = [:]
        let cfg = loadConfig()
        keys = (cfg["providers"] as? [String] ?? ["claude", "codex"]).filter { providers[$0] != nil }
        showUsed = (cfg["show"] as? String) == "used"
        let labels = cfg["showLabels"] as? Bool ?? true
        for key in keys.reversed() {  // first item created sits rightmost
            let it = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            it.button?.image = ringIcon(five: nil, week: nil)
            it.button?.imagePosition = labels ? .imageLeft : .imageOnly
            it.button?.title = labels ? providers[key]!.tag : ""
            items[key] = it
        }
        timer?.invalidate()
        let every = max(30, cfg["refreshSeconds"] as? Double ?? 300)  // floor: don't hammer the APIs
        timer = Timer.scheduledTimer(withTimeInterval: every, repeats: true) { [weak self] _ in self?.refresh() }
        refresh()
    }

    @objc func refresh() {
        let keys = self.keys
        DispatchQueue.global().async {
            let data = fetch(keys)
            DispatchQueue.main.async { self.render(data) }
        }
    }

    @objc func openConfig() {
        if !FileManager.default.fileExists(atPath: configURL.path) {
            try? FileManager.default.createDirectory(at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? defaultConfig.write(to: configURL, atomically: true, encoding: .utf8)
        }
        _ = try? Process.run(URL(fileURLWithPath: "/usr/bin/open"), arguments: ["-t", configURL.path])
    }

    @objc func quit() { NSApp.terminate(nil) }

    func render(_ data: [String: [Double?]]) {
        func fill(_ used: Double?) -> Double? { used.map { showUsed ? min(100, $0) : max(0, 100 - $0) } }
        func text(_ f: Double?) -> String { f.map { "\(Int($0.rounded())) % \(showUsed ? "used" : "left")" } ?? "?" }
        for key in keys {
            let u = data[key] ?? [nil, nil]
            let five = fill(u.first ?? nil), week = fill(u.last ?? nil)
            let name = providers[key]!.name
            items[key]?.button?.image = ringIcon(five: five, week: week)
            items[key]?.button?.toolTip = "\(name): 5 h \(text(five)) · week \(text(week))"
            let m = NSMenu()
            m.addItem(withTitle: name, action: nil, keyEquivalent: "")
            m.addItem(withTitle: "5 h: \(text(five))", action: nil, keyEquivalent: "")
            m.addItem(withTitle: "Week: \(text(week))", action: nil, keyEquivalent: "")
            m.addItem(.separator())
            for (title, sel, key) in [("Refresh", #selector(refresh), "r"), ("Open config…", #selector(openConfig), ","),
                                      ("Reload config", #selector(reload), ""), ("Quit", #selector(quit), "q")] {
                m.addItem(withTitle: title, action: sel, keyEquivalent: key).target = self
            }
            items[key]?.menu = m
        }
    }
}

if CommandLine.arguments.contains("--png") {  // self-check: dump a big preview of the icon
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 144, pixelsHigh: 144, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    ringIcon(five: 100, week: 25).draw(in: NSRect(x: 0, y: 0, width: 144, height: 144))
    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "/tmp/rings.png"))
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let bar = Bar()
app.run()
