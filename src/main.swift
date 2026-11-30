// Menu bar rings for Claude Code and Codex: outer arc = 5 h window, inner arc = week.
// Template images, so macOS tints them black/white by itself. One self-contained binary.
//
//   ai-usage-bar                      run the menu bar app
//   ai-usage-bar --print [claude|codex ...]   print "CL 100·2  CX 0·84" (% left: 5 h · week) and exit
//   ai-usage-bar --test | --png       self-checks
import Cocoa

// MARK: data
// Both endpoints are undocumented. Tokens are only refreshed by the CLIs themselves; when expired we
// report unknown (nil) and never refresh here: rotating refresh tokens could log the CLI out.

func warn(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }

func httpGet(_ url: String, _ headers: [String: String]) -> [String: Any]? {
    var req = URLRequest(url: URL(string: url)!, timeoutInterval: 8)
    headers.forEach { req.setValue($1, forHTTPHeaderField: $0) }
    let done = DispatchSemaphore(value: 0)
    var out: [String: Any]?
    URLSession.shared.dataTask(with: req) { data, resp, err in
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 200, let data = data { out = try? JSONSerialization.jsonObject(with: data) as? [String: Any] }
        else {
            let retry = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After").map { ", retry after \($0) s" } ?? ""
            warn("\(url): HTTP \(code)\(retry) \(err?.localizedDescription ?? "")")
        }
        done.signal()
    }.resume()
    done.wait()
    return out
}

/// Reads `d[window]["field"]` for each window name, as a percentage.
func percents(_ d: [String: Any], _ windows: [String], _ field: String) -> [Double?] {
    windows.map { (d[$0] as? [String: Any])?[field] as? Double }
}

func claudeUsage() -> [Double?] {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
    p.arguments = ["find-generic-password", "-s", "Claude Code-credentials", "-w"]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return [nil, nil] }
    let raw = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard p.terminationStatus == 0,
          let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
          let tok = (obj["claudeAiOauth"] as? [String: Any])?["accessToken"] as? String else {
        warn("claude: no credentials in Keychain (run `claude`, then /login; allow access)")
        return [nil, nil]
    }
    guard let d = httpGet("https://api.anthropic.com/api/oauth/usage",
                          ["Authorization": "Bearer \(tok)", "anthropic-beta": "oauth-2025-04-20",
                           // The endpoint answers HTTP 429 to unknown User-Agents but not to Claude Code's own.
                           "User-Agent": "claude-code/2.1.322"]) else { return [nil, nil] }
    return percents(d, ["five_hour", "seven_day"], "utilization")
}

func codexUsage() -> [Double?] {
    let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/auth.json")
    guard let data = try? Data(contentsOf: url),
          let t = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["tokens"] as? [String: Any],
          let tok = t["access_token"] as? String, let acc = t["account_id"] as? String else {
        warn("codex: no ~/.codex/auth.json (run `codex login`)")
        return [nil, nil]
    }
    guard let d = httpGet("https://chatgpt.com/backend-api/wham/usage",
                          ["Authorization": "Bearer \(tok)", "ChatGPT-Account-Id": acc]),
          let rl = d["rate_limit"] as? [String: Any] else { return [nil, nil] }
    return percents(rl, ["primary_window", "secondary_window"], "used_percent")
}

let providers: [String: (tag: String, name: String, usage: () -> [Double?])] = [
    "claude": ("CL", "Claude", claudeUsage), "codex": ("CX", "Codex", codexUsage)]
let allProviders = ["claude", "codex"]

func fetch(_ keys: [String]) -> [String: [Double?]] {
    Dictionary(uniqueKeysWithValues: keys.map { ($0, providers[$0]!.usage()) })
}

func left(_ used: Double?) -> String { used.map { String(max(0, Int((100 - $0).rounded()))) } ?? "?" }
func fmt(_ tag: String, _ u: [Double?]) -> String { "\(tag) \(left(u.first ?? nil))·\(left(u.last ?? nil))" }

// MARK: config
let configURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/ai-usage-bar/config.json")
let defaultConfig = """
{
  "providers": ["claude", "codex"],
  "refreshSeconds": 300,
  "showLabels": true,
  "show": "left"
}
"""

func loadConfig() -> [String: Any] {  // missing or broken file -> defaults
    guard let data = try? Data(contentsOf: configURL),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
    return obj
}

// MARK: icon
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

// MARK: app
final class Bar: NSObject {
    var items: [String: NSStatusItem] = [:]
    var keys: [String] = []
    var showUsed = false
    var timer: Timer?
    var last: [String: [Double?]] = [:]  // last good reading per provider, kept when a refresh fails (e.g. HTTP 429)
    var stale: Set<String> = []

    override init() {
        super.init()
        reload()
    }

    @objc func reload() {
        items.values.forEach { NSStatusBar.system.removeStatusItem($0) }
        items = [:]
        let cfg = loadConfig()
        keys = (cfg["providers"] as? [String] ?? allProviders).filter { providers[$0] != nil }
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
        let every = max(60, cfg["refreshSeconds"] as? Double ?? 300)  // floor: don't hammer the APIs
        timer = Timer.scheduledTimer(withTimeInterval: every, repeats: true) { [weak self] _ in self?.refresh() }
        refresh()
    }

    @objc func refresh() {
        let keys = self.keys
        DispatchQueue.global().async {
            let data = fetch(keys)
            DispatchQueue.main.async {
                self.stale = []
                for (k, v) in data {
                    if v.contains(where: { $0 != nil }) { self.last[k] = v } else if self.last[k] != nil { self.stale.insert(k) }
                }
                self.render(self.last)
            }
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
            items[key]?.button?.toolTip = "\(name): 5 h \(text(five)) · week \(text(week))" + (stale.contains(key) ? " (last known, refresh failed)" : "")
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

// MARK: entry point
let args = Array(CommandLine.arguments.dropFirst())

switch args.first {
case "--test":
    func check(_ ok: Bool, _ what: String) { if !ok { print("FAIL: \(what)"); exit(1) } }  // assert() is stripped by -O
    check(fmt("CL", [0.0, 98.0]) == "CL 100·2", "basic")
    check(fmt("CX", [100, nil]) == "CX 0·?", "unknown")
    check(fmt("CX", [120, 16]) == "CX 0·84", "never negative")
    print("ok")
case "--png":  // dump a big preview of the icon
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 144, pixelsHigh: 144, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    ringIcon(five: 100, week: 25).draw(in: NSRect(x: 0, y: 0, width: 144, height: 144))
    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "/tmp/rings.png"))
case "--print":
    let asked = args.dropFirst().filter { providers[$0] != nil }
    let keys = asked.isEmpty ? allProviders : Array(asked)
    let data = fetch(keys)
    print(keys.map { fmt(providers[$0]!.tag, data[$0] ?? [nil, nil]) }.joined(separator: "  "))
default:
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(Bar()) { app.run() }  // -O may free a local that is never read again
}
