// One menu bar icon for Claude Code and Codex: per provider a logo and two bars (top = 5 h window, bottom = week).
// Template images, so macOS tints them black/white by itself. One self-contained binary.
//
//   ai-usage-bar                      run the menu bar app
//   ai-usage-bar --print [claude|codex ...]   print "CL 100·2  CX 0·84" (% left: 5 h · week) and exit
//   ai-usage-bar --test | --png       self-checks
import Cocoa
import CryptoKit
import SwiftUI
import Charts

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

struct UsageWindow {
    let used: Double?
    let resetAt: Date?
}

struct UsageSnapshot {
    let five: UsageWindow
    let week: UsageWindow
    let limited: Bool
    let nextAvailable: Date?
    let blockedBy: String?

    init(five: UsageWindow, week: UsageWindow, serverLimited: Bool? = nil, now: Date = Date()) {
        self.five = five
        self.week = week
        let windows = [("5 h", five), ("week", week)]
        let exhausted = windows.filter { ($0.1.used ?? 0) >= 100 }
        limited = (serverLimited ?? false) || !exhausted.isEmpty
        let blockers = exhausted.isEmpty && limited
            ? windows.filter { ($0.1.resetAt ?? .distantPast) > now }
            : exhausted
        let missingResetOnExhaustedWindow = exhausted.contains { $0.1.resetAt == nil }
        let resets = blockers.compactMap { $0.1.resetAt }
        nextAvailable = !missingResetOnExhaustedWindow && resets.count == blockers.count
            ? (exhausted.isEmpty && limited ? resets.min() : resets.max())
            : nil
        blockedBy = exhausted.isEmpty ? nil : blockers.map(\.0).joined(separator: " + ")
    }
}

struct UsageSample: Codable {
    let date: Date
    let used: Double
    let resetAt: Date?
}

struct PaceForecast {
    let emptyAt: Date
    let resetAt: Date

    var stressed: Bool { emptyAt < resetAt }
}

func paceForecast(_ samples: [UsageSample], now: Date = Date()) -> PaceForecast? {
    let recent = samples.filter { now.timeIntervalSince($0.date) >= 0 && now.timeIntervalSince($0.date) <= 90 * 60 }
    guard let latest = recent.last, now.timeIntervalSince(latest.date) <= 30 * 60,
          latest.used < 100, let resetAt = latest.resetAt, resetAt > now else { return nil }
    let points = recent.filter { sample in
        guard let reset = sample.resetAt else { return false }
        return abs(reset.timeIntervalSince(resetAt)) <= 15 * 60
    }
    guard let first = points.first, points.count >= 2 else { return nil }
    let elapsed = latest.date.timeIntervalSince(first.date)
    guard elapsed >= 10 * 60, latest.used - first.used >= 0.5 else { return nil }

    let xs = points.map { $0.date.timeIntervalSince(first.date) }
    let ys = points.map(\.used)
    let meanX = xs.reduce(0, +) / Double(xs.count)
    let meanY = ys.reduce(0, +) / Double(ys.count)
    let variance = xs.reduce(0) { $0 + pow($1 - meanX, 2) }
    guard variance > 0 else { return nil }
    let rate = zip(xs, ys).reduce(0) { $0 + ($1.0 - meanX) * ($1.1 - meanY) } / variance
    guard rate > 0 else { return nil }

    let secondsToEmpty = (100 - latest.used) / rate
    return PaceForecast(emptyAt: latest.date.addingTimeInterval(secondsToEmpty), resetAt: resetAt)
}

func paceText(_ window: String, _ forecast: PaceForecast, now: Date = Date(), unit: String = "auto") -> String {
    if forecast.stressed {
        return "⚠ Stress — \(window) limit in \(countdown(forecast.emptyAt.timeIntervalSince(now), unit: unit)); resets in \(countdown(forecast.resetAt.timeIntervalSince(now), unit: unit))"
    }
    return "Pace OK — limit in \(countdown(forecast.emptyAt.timeIntervalSince(now), unit: unit)); resets in \(countdown(forecast.resetAt.timeIntervalSince(now), unit: unit))"
}

func appendPaceSample(_ sample: UsageSample, to history: [UsageSample], now: Date) -> [UsageSample]? {
    var history = history
    if let previous = history.last {
        let resetChanged: Bool
        if let oldReset = previous.resetAt, let newReset = sample.resetAt {
            // Allow polling jitter at the 15-minute setting; a real reset moves the deadline by hours or days.
            resetChanged = abs(oldReset.timeIntervalSince(newReset)) > 30 * 60
        } else {
            resetChanged = (previous.resetAt == nil) != (sample.resetAt == nil)
        }
        if resetChanged { history.removeAll() }
    }
    if let previous = history.last, now.timeIntervalSince(previous.date) < 60 { return nil }
    history.append(sample)
    return Array(history.filter { now.timeIntervalSince($0.date) >= 0 && now.timeIntervalSince($0.date) <= 7 * 24 * 3600 }.suffix(600))
}

func resetDate(_ value: Any?) -> Date? {
    if let n = number(value) { return Date(timeIntervalSince1970: n) }
    guard let text = value as? String else { return nil }
    if let seconds = Double(text) { return Date(timeIntervalSince1970: seconds) }
    let iso = ISO8601DateFormatter()
    iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return iso.date(from: text) ?? ISO8601DateFormatter().date(from: text)
}

func number(_ value: Any?) -> Double? {
    if let n = value as? NSNumber { return n.doubleValue }
    return value as? Double
}

func usageWindow(_ raw: Any?, percentKey: String, now: Date = Date()) -> UsageWindow {
    let d = raw as? [String: Any] ?? [:]
    let reset = resetDate(d["resets_at"] ?? d["reset_at"])
        ?? number(d["reset_after_seconds"]).map { now.addingTimeInterval($0) }
    return UsageWindow(used: number(d[percentKey]), resetAt: reset)
}

func codexWindows(_ rateLimit: [String: Any], now: Date = Date()) -> (five: UsageWindow, week: UsageWindow) {
    var five: UsageWindow?
    var week: UsageWindow?
    for (name, fallback) in [("primary_window", "five"), ("secondary_window", "week")] {
        guard let raw = rateLimit[name] as? [String: Any] else { continue }
        let window = usageWindow(raw, percentKey: "used_percent", now: now)
        if let seconds = number(raw["limit_window_seconds"]) {
            if seconds >= 172_800 { week = window } else { five = window }
        } else if fallback == "five" {
            five = window
        } else {
            week = window
        }
    }
    return (five ?? UsageWindow(used: nil, resetAt: nil), week ?? UsageWindow(used: nil, resetAt: nil))
}

func claudeUsage() -> UsageSnapshot? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
    p.arguments = ["find-generic-password", "-s", "Claude Code-credentials", "-w"]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return nil }
    let raw = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard p.terminationStatus == 0,
          let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
          let tok = (obj["claudeAiOauth"] as? [String: Any])?["accessToken"] as? String else {
        warn("claude: no credentials in Keychain (run `claude`, then /login; allow access)")
        return nil
    }
    guard let d = httpGet("https://api.anthropic.com/api/oauth/usage",
                          ["Authorization": "Bearer \(tok)", "anthropic-beta": "oauth-2025-04-20",
                           // The endpoint answers HTTP 429 to unknown User-Agents but not to Claude Code's own.
                           "User-Agent": "claude-code/2.1.322"]) else { return nil }
    return UsageSnapshot(five: usageWindow(d["five_hour"], percentKey: "utilization"),
                         week: usageWindow(d["seven_day"], percentKey: "utilization"))
}

func codexUsage() -> UsageSnapshot? {
    let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/auth.json")
    guard let data = try? Data(contentsOf: url),
          let t = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["tokens"] as? [String: Any],
          let tok = t["access_token"] as? String, let acc = t["account_id"] as? String else {
        warn("codex: no ~/.codex/auth.json (run `codex login`)")
        return nil
    }
    guard let d = httpGet("https://chatgpt.com/backend-api/wham/usage",
                          ["Authorization": "Bearer \(tok)", "ChatGPT-Account-Id": acc]),
          let rl = d["rate_limit"] as? [String: Any] else { return nil }
    let blocked = (rl["allowed"] as? Bool) == false || (rl["limit_reached"] as? Bool) == true
    let windows = codexWindows(rl)
    return UsageSnapshot(five: windows.five, week: windows.week, serverLimited: blocked)
}

let providers: [String: (tag: String, name: String, usage: () -> UsageSnapshot?)] = [
    "claude": ("CL", "Claude", claudeUsage), "codex": ("CX", "Codex", codexUsage)]
let allProviders = ["claude", "codex"]

func fetch(_ keys: [String]) -> [String: UsageSnapshot] {
    Dictionary(uniqueKeysWithValues: keys.compactMap { key in providers[key]!.usage().map { (key, $0) } })
}

func remoteData(_ url: URL, maxBytes: Int = 100_000_000) -> Data? {
    guard url.scheme == "https" else { return nil }
    var request = URLRequest(url: url, timeoutInterval: 30)
    request.setValue("ai-usage-bar", forHTTPHeaderField: "User-Agent")
    let semaphore = DispatchSemaphore(value: 0)
    var result: Data?
    URLSession.shared.dataTask(with: request) { data, response, _ in
        if (response as? HTTPURLResponse)?.statusCode == 200,
           let data, data.count <= maxBytes { result = data }
        semaphore.signal()
    }.resume()
    guard semaphore.wait(timeout: .now() + 35) == .success else { return nil }
    return result
}

func isNewerVersion(_ latest: String, than current: String) -> Bool {
    let clean: (String) -> String = { $0.hasPrefix("v") ? String($0.dropFirst()) : $0 }
    return clean(latest).compare(clean(current), options: [.numeric, .caseInsensitive]) == .orderedDescending
}

func versionIsValid(_ version: String) -> Bool {
    version.range(of: "^[0-9]+(\\.[0-9]+){2}$", options: .regularExpression) != nil
}

struct UpdateRelease {
    let version: String
    let url: URL
    let sha256: String
    let size: Int
}

enum ReleaseCheck {
    case available(UpdateRelease), current, failed
}

func parseLatestRelease(_ data: Data, current: String) -> ReleaseCheck {
    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let tag = json["tag_name"] as? String else { return .failed }
    let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
    guard versionIsValid(version) else { return .failed }
    guard isNewerVersion(tag, than: current) else { return .current }
    let expectedName = "ai-usage-bar-\(version).dmg"
    guard let assets = json["assets"] as? [[String: Any]],
          let asset = assets.first(where: { $0["name"] as? String == expectedName }),
          let urlText = asset["browser_download_url"] as? String,
          let url = URL(string: urlText), url.scheme == "https", url.host == "github.com", url.port == nil,
          url.path == "/rubenprietodiaz/ai-usage-bar/releases/download/\(tag)/\(expectedName)",
          let digest = asset["digest"] as? String, digest.range(of: "^sha256:[0-9a-fA-F]{64}$", options: .regularExpression) != nil,
          let size = asset["size"] as? Int, size > 0, size <= 100_000_000 else { return .failed }
    return .available(UpdateRelease(version: version, url: url, sha256: String(digest.dropFirst(7)).lowercased(), size: size))
}

func sha256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

func left(_ used: Double?) -> String { used.map { String(max(0, Int((100 - $0).rounded()))) } ?? "?" }
func percentageLeft(_ used: Double?, showingUsed: Bool) -> Double? {
    used.map { showingUsed ? min(100, max(0, $0)) : min(100, max(0, 100 - $0)) }
}
func fmt(_ tag: String, _ s: UsageSnapshot?) -> String {
    "\(tag) \(left(s?.five.used))·\(left(s?.week.used))"
}

func countdown(_ interval: TimeInterval, unit: String = "auto") -> String {
    let seconds = max(0, interval)
    let minutes = Int(ceil(seconds / 60))
    switch unit {
    case "minutes": return "\(minutes) min"
    case "hours": return String(format: "%.1f h", ceil(seconds / 360) / 10)
    case "days": return String(format: "%.1f d", ceil(seconds / 8640) / 10)
    default:
        if minutes == 0 { return "now" }
        let days = minutes / 1440, hours = (minutes % 1440) / 60, mins = minutes % 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(mins)m" }
        return "\(mins)m"
    }
}

func validCountdownUnit(_ value: String?) -> String {
    guard let value, ["auto", "minutes", "hours", "days"].contains(value) else { return "auto" }
    return value
}

func hasActiveCountdown(_ s: UsageSnapshot, now: Date = Date()) -> Bool {
    s.limited && (s.nextAvailable.map { $0 > now } ?? false)
}

func nextUseText(_ s: UsageSnapshot, now: Date = Date(), unit: String = "auto") -> String {
    guard s.limited else { return "Available now" }
    guard let date = s.nextAvailable else { return "Limit reached; reset unknown" }
    guard date > now else { return "Available now" }
    if let reason = s.blockedBy {
        return "Next use in \(countdown(date.timeIntervalSince(now), unit: unit)) (\(reason))"
    }
    return "Check limit again in \(countdown(date.timeIntervalSince(now), unit: unit))"
}

// MARK: config
let legacyConfigURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/ai-usage-bar/config.json")
let preferences = UserDefaults.standard

func loadConfig() -> [String: Any] {
    // Import the old JSON once; leave it untouched so an upgrade cannot discard settings.
    if !preferences.bool(forKey: "configMigrated") {
        if let data = try? Data(contentsOf: legacyConfigURL),
           let old = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let value = old["providers"] as? [String] { preferences.set(value, forKey: "providers") }
            if let value = old["refreshSeconds"] as? Double { preferences.set(max(60, value), forKey: "refreshSeconds") }
            if let value = old["showLogos"] as? Bool { preferences.set(value, forKey: "showLogos") }
            if let value = old["show"] as? String { preferences.set(value, forKey: "show") }
        }
        preferences.set(true, forKey: "configMigrated")
    }
    return [
        "providers": preferences.stringArray(forKey: "providers") ?? allProviders,
        "refreshSeconds": preferences.object(forKey: "refreshSeconds") as? Double ?? 300,
        "showLogos": preferences.object(forKey: "showLogos") as? Bool ?? true,
        "show": preferences.string(forKey: "show") ?? "left",
        "countdownUnit": validCountdownUnit(preferences.string(forKey: "countdownUnit"))
    ]
}

// MARK: icon
struct Reading { let key: String; let five: Double?; let week: Double?; let limited: Bool; let countdown: String? }

let brandMarks: [String: NSImage] = [
    "claude": NSImage(data: BrandMarks.claude)!, "codex": NSImage(data: BrandMarks.codex)!
]

/// Official app marks (transparent PNGs embedded by Makefile) plus two usage bars per provider.
func barsIcon(_ readings: [Reading], logos: Bool) -> NSImage {
    let logoW: CGFloat = 12, barW: CGFloat = 14, barH: CGFloat = 4, gap: CGFloat = 2, group: CGFloat = 7
    let font = NSFont.systemFont(ofSize: 10, weight: .semibold)
    let contentWidths = readings.map { r -> CGFloat in
        guard r.limited else { return barW }
        let label = (r.countdown ?? "?") as NSString
        return max(barW, ceil(label.size(withAttributes: [.font: font]).width) + 2)
    }
    let width = zip(readings, contentWidths).reduce(CGFloat(0)) { total, pair in
        total + (logos ? logoW + gap : 0) + pair.1
    } + group * CGFloat(max(0, readings.count - 1))
    let img = NSImage(size: NSSize(width: width, height: 18), flipped: false) { _ in
        var x: CGFloat = 0
        for (index, r) in readings.enumerated() {
            if logos, let mark = brandMarks[r.key] {
                mark.draw(in: NSRect(x: x, y: 3, width: logoW, height: 12),
                          from: NSRect(origin: .zero, size: mark.size), operation: .sourceOver,
                          fraction: 1, respectFlipped: false, hints: nil)
                x += logoW + gap
            }
            if r.limited {
                let label = NSAttributedString(string: r.countdown ?? "?", attributes: [.font: font, .foregroundColor: NSColor.black])
                label.draw(at: NSPoint(x: x, y: 3))
            } else {
                for (y, fill) in [(CGFloat(10), r.five), (CGFloat(4), r.week)] {
                    NSColor.black.withAlphaComponent(0.25).setFill()
                    NSBezierPath(roundedRect: NSRect(x: x, y: y, width: barW, height: barH), xRadius: 2, yRadius: 2).fill()
                    guard let f = fill, f > 0 else { continue }
                    NSColor.black.setFill()
                    let w = max(barH, barW * CGFloat(min(f, 100)) / 100)
                    NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: barH), xRadius: 2, yRadius: 2).fill()
                }
            }
            x += contentWidths[index] + group
        }
        return true
    }
    img.isTemplate = true
    return img
}

struct UsageChartPoint: Identifiable {
    let id: String
    let date: Date
    let used: Double
}

func projectionPoints(from observed: [UsageChartPoint], forecast: PaceForecast?) -> [UsageChartPoint] {
    guard let forecast, let latest = observed.last else { return [] }
    return [
        UsageChartPoint(id: "projection-start", date: latest.date, used: latest.used),
        UsageChartPoint(id: "projection-end", date: forecast.emptyAt, used: 100)
    ]
}

final class UsageGraphModel: ObservableObject {
    @Published var samples: [String: [UsageSample]] = [:]
    @Published var provider = allProviders[0]
    @Published var window = "five"
}

struct UsageGraphView: View {
    @ObservedObject var model: UsageGraphModel

    private var name: String { providers[model.provider]?.name ?? model.provider }
    private var windowName: String { model.window == "five" ? "5 h" : "Week" }
    private var samples: [UsageSample] { model.samples["\(model.provider):\(model.window)"] ?? [] }
    private var forecast: PaceForecast? { paceForecast(samples) }
    private var observed: [UsageChartPoint] {
        let now = Date()
        guard let latest = samples.last else { return [] }
        return samples.enumerated().compactMap { index, sample in
            guard now.timeIntervalSince(sample.date) >= 0, now.timeIntervalSince(sample.date) <= 6 * 3600 else { return nil }
            if let a = latest.resetAt, let b = sample.resetAt, abs(a.timeIntervalSince(b)) > 30 * 60 { return nil }
            if (latest.resetAt == nil) != (sample.resetAt == nil) { return nil }
            return UsageChartPoint(id: "observed-\(index)", date: sample.date, used: sample.used)
        }
    }
    private var projection: [UsageChartPoint] { projectionPoints(from: observed, forecast: forecast) }
    private var chartDomain: ClosedRange<Date> {
        let now = Date()
        let future = max(forecast?.emptyAt ?? now, samples.last?.resetAt ?? now)
        let end = max(future, now.addingTimeInterval(3600))
        let start = max(observed.first?.date ?? now.addingTimeInterval(-3600), now.addingTimeInterval(-6 * 3600))
        return start < end ? start...end : now.addingTimeInterval(-3600)...now.addingTimeInterval(3600)
    }
    private var resetAt: Date? { samples.last?.resetAt }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(name) — \(windowName) quota")
                .font(.title2.weight(.semibold))
            HStack(spacing: 18) {
                Picker("Provider", selection: $model.provider) {
                    ForEach(allProviders, id: \.self) { key in Text(providers[key]!.name).tag(key) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 260)
                Picker("Window", selection: $model.window) {
                    Text("5 h").tag("five")
                    Text("Week").tag("week")
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 190)
                Spacer()
            }
            Chart {
                RuleMark(y: .value("Limit", 100))
                    .foregroundStyle(.secondary.opacity(0.55))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                ForEach(observed) { point in
                    LineMark(x: .value("Time", point.date), y: .value("Used", point.used), series: .value("Series", "Observed"))
                        .foregroundStyle(Color.accentColor)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                }
                ForEach(projection) { point in
                    LineMark(x: .value("Time", point.date), y: .value("Used", point.used), series: .value("Series", "Projection"))
                        .foregroundStyle(forecast?.stressed == true ? Color.red : Color.orange)
                        .lineStyle(StrokeStyle(lineWidth: 2, dash: [6, 4]))
                }
                if let resetAt, chartDomain.contains(resetAt) {
                    RuleMark(x: .value("Reset", resetAt))
                        .foregroundStyle(.secondary)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                        .annotation(position: .top, alignment: .leading) {
                            Text("Reset \(resetAt.formatted(date: .omitted, time: .shortened))")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                }
                if let forecast {
                    PointMark(x: .value("Limit", forecast.emptyAt), y: .value("Used", 100))
                        .foregroundStyle(forecast.stressed ? Color.red : Color.orange)
                        .annotation(position: .top, alignment: .trailing) {
                            Text("100 % · \(forecast.emptyAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption2).foregroundStyle(forecast.stressed ? Color.red : Color.orange)
                        }
                }
            }
            .chartXScale(domain: chartDomain)
            .chartYScale(domain: 0...105)
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 5)) { _ in
                if chartDomain.upperBound.timeIntervalSince(chartDomain.lowerBound) > 24 * 3600 {
                    AxisValueLabel(format: .dateTime.weekday(.abbreviated).hour())
                } else {
                    AxisValueLabel(format: .dateTime.hour().minute())
                }
            } }
            .chartYAxis { AxisMarks(values: [0, 50, 100]) { value in
                AxisGridLine()
                AxisValueLabel { if let percent = value.as(Int.self) { Text("\(percent) %") } }
            } }
            .frame(minHeight: 300)
            Group {
                if let forecast, forecast.stressed {
                    Text("⚠ Estimated limit at \(forecast.emptyAt.formatted(date: .abbreviated, time: .shortened)); reset at \(forecast.resetAt.formatted(date: .abbreviated, time: .shortened)).")
                        .foregroundStyle(.red)
                } else if let forecast {
                    Text("Estimated limit at \(forecast.emptyAt.formatted(date: .abbreviated, time: .shortened)), after reset at \(forecast.resetAt.formatted(date: .abbreviated, time: .shortened)); the projection beyond reset is hypothetical.")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Collecting local readings; an estimate needs at least 10 minutes of usage data.")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.callout)
        }
        .padding(20)
        .frame(minWidth: 720, minHeight: 460)
        .navigationTitle("\(name) — \(windowName) Usage")
    }
}

final class UsageGraphController {
    let model = UsageGraphModel()
    let window: NSWindow

    init() {
        let host = NSHostingController(rootView: UsageGraphView(model: model))
        window = NSWindow(contentViewController: host)
        window.title = "AI Usage Bar — Usage Graph"
        window.setContentSize(NSSize(width: 780, height: 500))
        window.styleMask.insert(.resizable)
    }

    func show(samples: [String: [UsageSample]]) {
        model.samples = samples
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}

// MARK: app
final class Bar: NSObject {
    var item: NSStatusItem?
    var keys: [String] = []
    var showUsed = false
    var logos = true
    var countdownUnit = "auto"
    var timer: Timer?
    var countdownTimer: Timer?
    var last: [String: UsageSnapshot] = [:]  // last good reading per provider, kept when a refresh fails (e.g. HTTP 429)
    var graphController: UsageGraphController?
    var paceSamples: [String: [UsageSample]] = {
        guard let data = preferences.data(forKey: "paceSamples.v1") else { return [:] }
        return (try? JSONDecoder().decode([String: [UsageSample]].self, from: data)) ?? [:]
    }()
    var stale: Set<String> = []
    var updateCheckInProgress = false
    var updateProgressLabel = "Checking for Updates…"

    override init() {
        super.init()
        reload()
    }

    @objc func reload() {
        let cfg = loadConfig()
        keys = (cfg["providers"] as? [String] ?? allProviders).filter { providers[$0] != nil }
        showUsed = (cfg["show"] as? String) == "used"
        logos = cfg["showLogos"] as? Bool ?? true
        countdownUnit = cfg["countdownUnit"] as? String ?? "auto"
        if item == nil { item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength) }
        timer?.invalidate()
        countdownTimer?.invalidate()
        let every = max(60, cfg["refreshSeconds"] as? Double ?? 300)  // floor: don't hammer the APIs
        timer = Timer.scheduledTimer(withTimeInterval: every, repeats: true) { [weak self] _ in self?.refresh() }
        let displayTimer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in self?.render() }
        countdownTimer = displayTimer
        RunLoop.main.add(displayTimer, forMode: .common)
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
                    self.last[k] = v
                    self.recordPaceSamples(k, v)
                }
                for key in keys where data[key] == nil && self.last[key] != nil { self.stale.insert(key) }
                self.render()
            }
        }
    }

    func recordPaceSamples(_ provider: String, _ snapshot: UsageSnapshot, now: Date = Date()) {
        var changed = false
        for (window, reading) in [("five", snapshot.five), ("week", snapshot.week)] {
            guard let used = reading.used, used.isFinite, (0...100).contains(used) else { continue }
            let key = "\(provider):\(window)"
            let sample = UsageSample(date: now, used: used, resetAt: reading.resetAt)
            guard let samples = appendPaceSample(sample, to: paceSamples[key] ?? [], now: now) else { continue }
            paceSamples[key] = samples
            changed = true
        }
        if changed, let data = try? JSONEncoder().encode(paceSamples) {
            preferences.set(data, forKey: "paceSamples.v1")
        }
    }

    @objc func toggleProvider(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        var selected = Set(keys)
        if selected.contains(key) {
            guard selected.count > 1 else { return }
            selected.remove(key)
        } else {
            selected.insert(key)
        }
        preferences.set(allProviders.filter { selected.contains($0) }, forKey: "providers")
        reload()
    }

    @objc func toggleLogos(_ sender: NSMenuItem) {
        preferences.set(!logos, forKey: "showLogos")
        reload()
    }

    @objc func setShowMode(_ sender: NSMenuItem) {
        guard let mode = sender.representedObject as? String else { return }
        preferences.set(mode, forKey: "show")
        reload()
    }

    @objc func setRefreshInterval(_ sender: NSMenuItem) {
        preferences.set(Double(sender.tag), forKey: "refreshSeconds")
        reload()
    }

    @objc func setCountdownUnit(_ sender: NSMenuItem) {
        guard let unit = sender.representedObject as? String else { return }
        preferences.set(unit, forKey: "countdownUnit")
        reload()
    }

    @objc func quit() { NSApp.terminate(nil) }

    @objc func showUsageGraph() {
        if graphController == nil { graphController = UsageGraphController() }
        graphController?.show(samples: paceSamples)
    }

    func showUpdateAlert(title: String, message: String, buttons: [String]) -> Int {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        buttons.forEach { alert.addButton(withTitle: $0) }
        return alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }

    @objc func checkForUpdates() {
        guard !updateCheckInProgress else { return }
        let ownURL = Bundle.main.bundleURL.standardizedFileURL
        let userApplications = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").standardizedFileURL.path + "/"
        guard Bundle.main.bundleIdentifier == "com.github.rubenprietodiaz.ai-usage-bar",
              ownURL.pathExtension == "app",
              (ownURL.path.hasPrefix("/Applications/") || ownURL.path.hasPrefix(userApplications)) else {
            _ = showUpdateAlert(title: "Check for Updates", message: "Move AI Usage Bar into Applications before checking for updates.", buttons: ["OK"])
            return
        }
        updateCheckInProgress = true
        updateProgressLabel = "Checking for Updates…"
        render()
        DispatchQueue.global(qos: .utility).async {
            let endpoint = URL(string: "https://api.github.com/repos/rubenprietodiaz/ai-usage-bar/releases/latest")!
            let result = remoteData(endpoint).map {
                parseLatestRelease($0, current: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0")
            } ?? .failed
            DispatchQueue.main.async {
                self.updateCheckInProgress = false
                self.updateProgressLabel = "Checking for Updates…"
                self.render()
                switch result {
                case .failed:
                    _ = self.showUpdateAlert(title: "Update check failed", message: "Could not read the latest GitHub release. Check your connection and try again.", buttons: ["OK"])
                case .current:
                    _ = self.showUpdateAlert(title: "You're up to date", message: "AI Usage Bar is already on the latest release.", buttons: ["OK"])
                case .available(let release):
                    let choice = self.showUpdateAlert(title: "Version \(release.version) is available", message: "Download the verified DMG now? You'll replace the app from Applications manually after quitting it.", buttons: ["Download Update", "Later"])
                    if choice == 0 { self.downloadUpdate(release) }
                }
            }
        }
    }

    func downloadUpdate(_ release: UpdateRelease) {
        updateCheckInProgress = true
        updateProgressLabel = "Downloading Update…"
        render()
        DispatchQueue.global(qos: .utility).async {
            let result: Result<URL, Error>
            do {
                guard let dmg = remoteData(release.url),
                      dmg.count == release.size,
                      sha256(dmg) == release.sha256 else {
                    throw NSError(domain: "ai-usage-bar", code: 1, userInfo: [NSLocalizedDescriptionKey: "The downloaded DMG did not match GitHub's size and SHA-256 digest."])
                }
                let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
                try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
                var destination = downloads.appendingPathComponent("ai-usage-bar-\(release.version).dmg")
                if FileManager.default.fileExists(atPath: destination.path) {
                    destination = downloads.appendingPathComponent("ai-usage-bar-\(release.version)-\(UUID().uuidString.prefix(8)).dmg")
                }
                try dmg.write(to: destination, options: .atomic)
                let quarantine = "0081;\(String(Int(Date().timeIntervalSince1970), radix: 16));AI%20Usage%20Bar;\(release.url.absoluteString)"
                let markQuarantine = Process()
                markQuarantine.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
                markQuarantine.arguments = ["-w", "com.apple.quarantine", quarantine, destination.path]
                try markQuarantine.run()
                markQuarantine.waitUntilExit()
                guard markQuarantine.terminationStatus == 0 else {
                    try? FileManager.default.removeItem(at: destination)
                    throw NSError(domain: "ai-usage-bar", code: 2, userInfo: [NSLocalizedDescriptionKey: "Could not preserve macOS quarantine checks on the downloaded DMG."])
                }
                result = .success(destination)
            } catch {
                result = .failure(error)
            }
            DispatchQueue.main.async {
                self.updateCheckInProgress = false
                self.updateProgressLabel = "Checking for Updates…"
                self.render()
                switch result {
                case .success(let file):
                    NSWorkspace.shared.activateFileViewerSelecting([file])
                    _ = self.showUpdateAlert(title: "Update downloaded", message: "The DMG is selected in Downloads. Quit AI Usage Bar, open the DMG, and drag its app into Applications, replacing the old copy. macOS may ask you to approve the new version because it isn't signed or notarized.", buttons: ["OK"])
                case .failure(let error):
                    _ = self.showUpdateAlert(title: "Download failed", message: error.localizedDescription, buttons: ["OK"])
                }
            }
        }
    }

    func render() {
        func fill(_ used: Double?) -> Double? { percentageLeft(used, showingUsed: showUsed) }
        func text(_ f: Double?) -> String { f.map { "\(Int($0.rounded())) % \(showUsed ? "used" : "left")" } ?? "?" }
        let menu = NSMenu()
        var readings: [Reading] = []
        var tips: [String] = []
        var anyStress = false
        for key in keys {
            let snapshot = last[key]
            let five = fill(snapshot?.five.used), week = fill(snapshot?.week.used)
            let name = providers[key]!.name
            let forecasts: [(String, PaceForecast)] = [
                ("5 h", paceForecast(paceSamples["\(key):five"] ?? [])),
                ("Week", paceForecast(paceSamples["\(key):week"] ?? []))
            ].compactMap { window, forecast in forecast.map { (window, $0) } }
            let providerStress = forecasts.contains { $0.1.stressed }
            anyStress = anyStress || providerStress
            let reset = snapshot?.nextAvailable
            let locked = snapshot.map { hasActiveCountdown($0) } ?? false
            readings.append(Reading(key: key, five: five, week: week, limited: locked,
                                    countdown: reset.map { countdown($0.timeIntervalSinceNow, unit: countdownUnit) }))
            let status = snapshot.map { nextUseText($0, unit: countdownUnit) } ?? "Usage unavailable"
            let staleNote = stale.contains(key) ? " · last reading" : ""
            tips.append("\(name): \(status)\(staleNote)")
            for (window, forecast) in forecasts {
                let line = paceText(window, forecast, unit: countdownUnit)
                tips.append("\(name): \(line)")
            }
            if menu.items.count > 0 { menu.addItem(.separator()) }
            menu.addItem(withTitle: name + (providerStress ? " ⚠" : ""), action: nil, keyEquivalent: "")
            menu.addItem(withTitle: "5 h: \(text(fill(snapshot?.five.used)))", action: nil, keyEquivalent: "")
            menu.addItem(withTitle: "Week: \(text(fill(snapshot?.week.used)))", action: nil, keyEquivalent: "")
            menu.addItem(withTitle: status + staleNote, action: nil, keyEquivalent: "")
            for (window, forecast) in forecasts {
                menu.addItem(withTitle: paceText(window, forecast, unit: countdownUnit), action: nil, keyEquivalent: "")
            }
            if forecasts.isEmpty, snapshot?.five.used != nil || snapshot?.week.used != nil {
                menu.addItem(withTitle: "Pace estimate appears after enough local usage readings", action: nil, keyEquivalent: "")
            }
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Usage Graph…", action: #selector(showUsageGraph), keyEquivalent: "g").target = self
        let settings = NSMenuItem(title: "Settings", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        for key in allProviders {
            let option = NSMenuItem(title: providers[key]!.name, action: #selector(toggleProvider(_:)), keyEquivalent: "")
            option.target = self
            option.representedObject = key
            option.state = keys.contains(key) ? .on : .off
            submenu.addItem(option)
        }
        submenu.addItem(.separator())
        let logoOption = NSMenuItem(title: "Show provider logos", action: #selector(toggleLogos(_:)), keyEquivalent: "")
        logoOption.target = self
        logoOption.state = logos ? .on : .off
        submenu.addItem(logoOption)
        submenu.addItem(.separator())
        let display = NSMenuItem(title: "Bars show remaining", action: nil, keyEquivalent: "")
        let displayMenu = NSMenu()
        for (title, mode) in [("Remaining", "left"), ("Used", "used")] {
            let option = NSMenuItem(title: title, action: #selector(setShowMode(_:)), keyEquivalent: "")
            option.target = self
            option.representedObject = mode
            option.state = (showUsed == (mode == "used")) ? .on : .off
            displayMenu.addItem(option)
        }
        submenu.setSubmenu(displayMenu, for: display)
        submenu.addItem(display)
        let units = NSMenuItem(title: "Blocked countdown units", action: nil, keyEquivalent: "")
        let unitsMenu = NSMenu()
        for (title, unit) in [("Automatic", "auto"), ("Minutes", "minutes"), ("Hours", "hours"), ("Days", "days")] {
            let option = NSMenuItem(title: title, action: #selector(setCountdownUnit(_:)), keyEquivalent: "")
            option.target = self
            option.representedObject = unit
            option.state = countdownUnit == unit ? .on : .off
            unitsMenu.addItem(option)
        }
        submenu.setSubmenu(unitsMenu, for: units)
        submenu.addItem(units)
        let interval = NSMenuItem(title: "Refresh interval", action: nil, keyEquivalent: "")
        let intervalMenu = NSMenu()
        for seconds in [60, 120, 300, 600, 900] {
            let option = NSMenuItem(title: "Every \(seconds / 60) min", action: #selector(setRefreshInterval(_:)), keyEquivalent: "")
            option.target = self
            option.tag = seconds
            option.state = (preferences.object(forKey: "refreshSeconds") as? Double ?? 300) == Double(seconds) ? .on : .off
            intervalMenu.addItem(option)
        }
        submenu.setSubmenu(intervalMenu, for: interval)
        submenu.addItem(interval)
        menu.setSubmenu(submenu, for: settings)
        menu.addItem(settings)
        menu.addItem(withTitle: "Refresh", action: #selector(refresh), keyEquivalent: "r").target = self
        let updates = NSMenuItem(title: updateCheckInProgress ? updateProgressLabel : "Check for Updates…",
                                 action: #selector(checkForUpdates), keyEquivalent: "")
        updates.target = self
        updates.isEnabled = !updateCheckInProgress
        menu.addItem(updates)
        menu.addItem(withTitle: "Quit", action: #selector(quit), keyEquivalent: "q").target = self
        graphController?.model.samples = paceSamples
        item?.button?.image = barsIcon(readings, logos: logos)
        item?.button?.imagePosition = .imageLeft
        item?.button?.title = anyStress ? " ⚠" : ""
        item?.button?.toolTip = tips.joined(separator: "\n")
        item?.menu = menu
    }
}

// MARK: entry point
let args = Array(CommandLine.arguments.dropFirst())

switch args.first {
case "--test":
    func check(_ ok: Bool, _ what: String) { if !ok { print("FAIL: \(what)"); exit(1) } }  // assert() is stripped by -O
    let now = Date(timeIntervalSince1970: 1_000)
    let sessionReset = Date(timeIntervalSince1970: 4_600)
    let weekReset = Date(timeIntervalSince1970: 90_000)
    let open = UsageWindow(used: 40, resetAt: weekReset)
    let blocked = UsageSnapshot(five: UsageWindow(used: 100, resetAt: sessionReset), week: open, now: now)
    let bothBlocked = UsageSnapshot(five: UsageWindow(used: 100, resetAt: sessionReset),
                                    week: UsageWindow(used: 100, resetAt: weekReset), now: now)
    check(fmt("CL", UsageSnapshot(five: UsageWindow(used: 0, resetAt: sessionReset),
                                   week: UsageWindow(used: 98, resetAt: weekReset))) == "CL 100·2", "basic")
    check(fmt("CX", nil) == "CX ?·?", "unknown")
    check(percentageLeft(38, showingUsed: false) == 62, "used 38 means 62 left")
    check(percentageLeft(38, showingUsed: true) == 38, "show used directly")
    check(percentageLeft(102, showingUsed: false) == 0 && percentageLeft(-2, showingUsed: true) == 0, "clamp malformed percentages")
    check(fmt("CX", UsageSnapshot(five: UsageWindow(used: 100, resetAt: sessionReset), week: open)) == "CX 0·60", "percentage clamp")
    check(blocked.nextAvailable == sessionReset && blocked.blockedBy == "5 h", "choose exhausted 5 h window")
    check(bothBlocked.nextAvailable == weekReset && bothBlocked.blockedBy == "5 h + week", "wait for all exhausted windows")
    check(nextUseText(blocked, now: now) == "Next use in 1h 0m (5 h)", "countdown text")
    check(hasActiveCountdown(blocked, now: now) && !hasActiveCountdown(blocked, now: sessionReset), "countdown ends at reset")
    check(nextUseText(blocked, now: sessionReset) == "Available now", "expired reset shows available")
    check(nextUseText(blocked, now: now, unit: "minutes") == "Next use in 60 min (5 h)", "countdown minutes preference")
    check(nextUseText(blocked, now: now, unit: "hours") == "Next use in 1.0 h (5 h)", "countdown hours preference")
    check(nextUseText(blocked, now: now, unit: "days") == "Next use in 0.1 d (5 h)", "countdown days preference")
    check(countdown(-1) == "now" && countdown(90_000) == "1d 1h", "countdown edges")
    check(validCountdownUnit(nil) == "auto" && validCountdownUnit("invalid") == "auto" && validCountdownUnit("hours") == "hours",
          "safe countdown unit defaults")
    let paceNow = Date(timeIntervalSince1970: 20_000)
    let paceReset = paceNow.addingTimeInterval(3 * 3600)
    let stressed = [UsageSample(date: paceNow.addingTimeInterval(-20 * 60), used: 20, resetAt: paceReset),
                    UsageSample(date: paceNow.addingTimeInterval(-10 * 60), used: 50, resetAt: paceReset),
                    UsageSample(date: paceNow, used: 80, resetAt: paceReset)]
    let stressedForecast = paceForecast(stressed, now: paceNow)
    check(stressedForecast?.stressed == true && abs(stressedForecast!.emptyAt.timeIntervalSince(paceNow) - 400) < 1,
          "forecast high pace and exhaustion before reset")
    let observedPoints = stressed.map { UsageChartPoint(id: "\($0.date.timeIntervalSince1970)", date: $0.date, used: $0.used) }
    let projectedPoints = projectionPoints(from: observedPoints, forecast: stressedForecast)
    check(projectedPoints.count == 2 && projectedPoints[0].date == paceNow && projectedPoints[0].used == 80 &&
          projectedPoints[1].date == stressedForecast!.emptyAt && projectedPoints[1].used == 100,
          "dashed forecast connects latest reading to predicted 100 percent time")
    check(paceText("5 h", stressedForecast!, now: paceNow) == "⚠ Stress — 5 h limit in 7m; resets in 3h 0m",
          "visible high-pace warning includes exhaustion and reset estimates")
    let sustainable = [UsageSample(date: paceNow.addingTimeInterval(-20 * 60), used: 40, resetAt: paceReset),
                       UsageSample(date: paceNow.addingTimeInterval(-10 * 60), used: 41, resetAt: paceReset),
                       UsageSample(date: paceNow, used: 42, resetAt: paceReset)]
    check(paceForecast(sustainable, now: paceNow)?.stressed == false, "sustainable pace")
    check(paceText("Week", paceForecast(sustainable, now: paceNow)!, now: paceNow) == "Pace OK — limit in 9h 40m; resets in 3h 0m",
          "sustainable menu status")
    check(paceForecast([stressed[0]], now: paceNow) == nil, "need multiple readings")
    check(paceForecast([UsageSample(date: paceNow.addingTimeInterval(-5 * 60), used: 20, resetAt: paceReset), stressed[1]], now: paceNow) == nil,
          "need at least ten minutes of readings")
    check(paceForecast([stressed[0], stressed[1]], now: paceNow.addingTimeInterval(31 * 60)) == nil,
          "ignore stale samples")
    let jittered = [UsageSample(date: paceNow.addingTimeInterval(-20 * 60), used: 40, resetAt: paceReset),
                    UsageSample(date: paceNow.addingTimeInterval(-10 * 60), used: 41, resetAt: paceReset.addingTimeInterval(-10 * 60))]
    check(appendPaceSample(jittered[1], to: [jittered[0]], now: paceNow.addingTimeInterval(-10 * 60))?.count == 2,
          "keep samples across reset timestamp jitter")
    let actualReset = UsageSample(date: paceNow, used: 2, resetAt: paceReset.addingTimeInterval(5 * 3600))
    check(appendPaceSample(actualReset, to: jittered, now: paceNow)?.count == 1,
          "discard prior window after real reset")
    check(paceForecast([UsageSample(date: paceNow.addingTimeInterval(-20 * 60), used: 20, resetAt: paceReset),
                        UsageSample(date: paceNow.addingTimeInterval(-10 * 60), used: 20, resetAt: paceReset)], now: paceNow) == nil,
          "flat usage has no exhaustion forecast")
    check(brandMarks["claude"]?.size.width == 50 && brandMarks["codex"]?.size.width == 64, "embedded brand marks")
    let reordered = codexWindows(["primary_window": ["used_percent": 12, "limit_window_seconds": 604_800, "reset_at": 10_000],
                                  "secondary_window": ["used_percent": 70, "limit_window_seconds": 18_000, "reset_after_seconds": 3_600]], now: now)
    check(reordered.five.used == 70 && reordered.week.used == 12, "Codex windows classified by duration: five=\(String(describing: reordered.five.used)), week=\(String(describing: reordered.week.used))")
    check(reordered.five.resetAt == Date(timeIntervalSince1970: 4_600), "Codex reset_after_seconds fallback")
    let unknownBlock = UsageSnapshot(five: UsageWindow(used: 20, resetAt: sessionReset),
                                     week: open, serverLimited: true, now: now)
    check(nextUseText(unknownBlock, now: now) == "Check limit again in 1h 0m", "unknown server-side limit with known window reset")
    let unknownReset = UsageSnapshot(five: UsageWindow(used: 100, resetAt: nil), week: open,
                                     serverLimited: true, now: now)
    check(unknownReset.nextAvailable == nil, "server limit without reliable reset stays unknown")
    let unknownReading = Reading(key: "claude", five: 0, week: 60, limited: hasActiveCountdown(unknownReset, now: now),
                                 countdown: unknownReset.nextAvailable.map { countdown($0.timeIntervalSince(now)) })
    check(!unknownReading.limited, "do not replace bars with a fabricated countdown")
    let readings = [Reading(key: "claude", five: 0, week: 0, limited: true, countdown: "48 min"),
                    Reading(key: "codex", five: 80, week: 40, limited: false, countdown: nil)]
    check(barsIcon(readings, logos: true).size.width > barsIcon([readings[1]], logos: true).size.width,
          "blocked provider replaces bars with a readable countdown while available provider keeps bars")
    let missingReset = UsageSnapshot(five: UsageWindow(used: 100, resetAt: nil), week: open, now: now)
    check(missingReset.nextAvailable == nil, "do not invent next use when an exhausted window has no reset")
    check(resetDate("4600") == sessionReset, "numeric reset date string")
    check(versionIsValid("1.2.3") && !versionIsValid("v1.2.3") && !versionIsValid("1.2"), "strict release version")
    check(isNewerVersion("v0.10.0", than: "0.9.9") && !isNewerVersion("v0.1.0", than: "0.1.0"), "numeric release ordering")
    let releaseJSON = #"{"tag_name":"v0.2.0","assets":[{"name":"ai-usage-bar-0.2.0.dmg","browser_download_url":"https://github.com/rubenprietodiaz/ai-usage-bar/releases/download/v0.2.0/ai-usage-bar-0.2.0.dmg","digest":"sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","size":1234}]}"#
    if case .available(let release) = parseLatestRelease(Data(releaseJSON.utf8), current: "0.1.0") {
        check(release.version == "0.2.0" && release.url.scheme == "https" && release.size == 1234 && release.sha256 == String(repeating: "a", count: 64), "valid update release parse")
    } else { check(false, "valid update release parse") }
    let hostileJSON = releaseJSON.replacingOccurrences(of: "https://github.com/", with: "https://evil.example/")
    if case .failed = parseLatestRelease(Data(hostileJSON.utf8), current: "0.1.0") {} else { check(false, "reject external asset host") }
    let malformedDigest = releaseJSON.replacingOccurrences(of: String(repeating: "a", count: 64), with: "bad")
    if case .failed = parseLatestRelease(Data(malformedDigest.utf8), current: "0.1.0") {} else { check(false, "reject malformed SHA-256") }

    print("ok")
case "--png":  // dump an 8x preview of the icon
    let icon = barsIcon([Reading(key: "claude", five: 100, week: 25, limited: false, countdown: nil),
                         Reading(key: "codex", five: 40, week: 84, limited: false, countdown: nil)], logos: true)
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
    print(keys.map { fmt(providers[$0]!.tag, data[$0]) }.joined(separator: "  "))
default:
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(Bar()) { app.run() }  // -O may free a local that is never read again
}
