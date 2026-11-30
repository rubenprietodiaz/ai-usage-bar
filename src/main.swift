// One menu bar icon for Claude Code and Codex: per provider a logo and two bars (top = 5 h window, bottom = week).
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
  "showLogos": true,
  "show": "left"
}
"""

func loadConfig() -> [String: Any] {  // missing or broken file -> defaults
    guard let data = try? Data(contentsOf: configURL),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
    return obj
}

// MARK: icon
struct Reading { let key: String; let five: Double?; let week: Double? }  // fill 0...100, nil = unknown

/// Simplified monochrome marks (~10 pt) so the two providers can be told apart without text.
func drawLogo(_ key: String, at c: NSPoint) {
    NSColor.black.set()
    if key == "claude" {  // spark: irregular rays
        let lengths: [CGFloat] = [4.8, 3.4, 4.2, 3.2, 4.9, 3.5, 4.4, 3.1, 4.7, 3.3, 4.1, 3.6]
        for (i, len) in lengths.enumerated() {
            let a = CGFloat(i) * .pi / 6
            let p = NSBezierPath()
            p.move(to: NSPoint(x: c.x + 0.8 * cos(a), y: c.y + 0.8 * sin(a)))
            p.line(to: NSPoint(x: c.x + len * cos(a), y: c.y + len * sin(a)))
            p.lineWidth = 1.3
            p.lineCapStyle = .round
            p.stroke()
        }
    } else {  // blossom: six interlocking petals
        for k in 0..<6 {
            let p = NSBezierPath(roundedRect: NSRect(x: -1.2, y: 0.4, width: 2.4, height: 4.4), xRadius: 1.2, yRadius: 1.2)
            var t = AffineTransform(translationByX: c.x, byY: c.y)
            t.rotate(byDegrees: CGFloat(k) * 60)
            p.transform(using: t)
            p.lineWidth = 0.9
            p.stroke()
        }
    }
}

/// One image for everything: per provider [logo] + two bars (top = 5 h, bottom = week).
func barsIcon(_ readings: [Reading], logos: Bool) -> NSImage {
    let logoW: CGFloat = 11, barW: CGFloat = 14, barH: CGFloat = 4, gap: CGFloat = 2, group: CGFloat = 7
    let each = (logos ? logoW + gap : 0) + barW
    let width = each * CGFloat(readings.count) + group * CGFloat(max(0, readings.count - 1))
    let img = NSImage(size: NSSize(width: width, height: 18), flipped: false) { _ in
        var x: CGFloat = 0
        for r in readings {
            if logos {
                drawLogo(r.key, at: NSPoint(x: x + logoW / 2, y: 9))
                x += logoW + gap
            }
            for (y, fill) in [(CGFloat(10), r.five), (CGFloat(4), r.week)] {
                NSColor.black.withAlphaComponent(0.25).setFill()
                NSBezierPath(roundedRect: NSRect(x: x, y: y, width: barW, height: barH), xRadius: 2, yRadius: 2).fill()
                guard let f = fill, f > 0 else { continue }
                NSColor.black.setFill()
                let w = max(barH, barW * CGFloat(min(f, 100)) / 100)  // a tiny value still shows as a dot
                NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: barH), xRadius: 2, yRadius: 2).fill()
            }
            x += barW + group
        }
        return true
    }
    img.isTemplate = true
    return img
}

// MARK: app
final class Bar: NSObject {
    var item: NSStatusItem?
    var keys: [String] = []
    var showUsed = false
    var logos = true
    var timer: Timer?
    var last: [String: [Double?]] = [:]  // last good reading per provider, kept when a refresh fails (e.g. HTTP 429)
    var stale: Set<String> = []

    override init() {
        super.init()
        reload()
    }

    @objc func reload() {
        let cfg = loadConfig()
        keys = (cfg["providers"] as? [String] ?? allProviders).filter { providers[$0] != nil }
        showUsed = (cfg["show"] as? String) == "used"
        logos = cfg["showLogos"] as? Bool ?? true
        if item == nil { item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength) }
        timer?.invalidate()
        let every = max(60, cfg["refreshSeconds"] as? Double ?? 300)  // floor: don't hammer the APIs
        timer = Timer.scheduledTimer(withTimeInterval: every, repeats: true) { [weak self] _ in self?.refresh() }
        render()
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
                self.render()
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

    func render() {
        func fill(_ used: Double?) -> Double? { used.map { showUsed ? min(100, $0) : max(0, 100 - $0) } }
        func text(_ f: Double?) -> String { f.map { "\(Int($0.rounded())) % \(showUsed ? "used" : "left")" } ?? "?" }
        let menu = NSMenu()
        var readings: [Reading] = []
        var tips: [String] = []
        for key in keys {
            let u = last[key] ?? [nil, nil]
            let five = fill(u.first ?? nil), week = fill(u.last ?? nil)
            let name = providers[key]!.name
            readings.append(Reading(key: key, five: five, week: week))
            tips.append("\(name): 5 h \(text(five)) · week \(text(week))" + (stale.contains(key) ? " (last known)" : ""))
            if menu.items.count > 0 { menu.addItem(.separator()) }
            menu.addItem(withTitle: name, action: nil, keyEquivalent: "")
            menu.addItem(withTitle: "5 h: \(text(five))", action: nil, keyEquivalent: "")
            menu.addItem(withTitle: "Week: \(text(week))", action: nil, keyEquivalent: "")
        }
        menu.addItem(.separator())
        for (title, sel, key) in [("Refresh", #selector(refresh), "r"), ("Open config…", #selector(openConfig), ","),
                                  ("Reload config", #selector(reload), ""), ("Quit", #selector(quit), "q")] {
            menu.addItem(withTitle: title, action: sel, keyEquivalent: key).target = self
        }
        item?.button?.image = barsIcon(readings, logos: logos)
        item?.button?.toolTip = tips.joined(separator: "\n")
        item?.menu = menu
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
case "--png":  // dump an 8x preview of the icon
    let icon = barsIcon([Reading(key: "claude", five: 100, week: 25), Reading(key: "codex", five: 40, week: 84)], logos: true)
    let w = Int(icon.size.width) * 8, h = Int(icon.size.height) * 8
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    icon.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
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
