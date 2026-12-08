import AppKit
import ApplicationServices
import QuartzCore
import ServiceManagement
import SwiftUI
import UserNotifications

// MARK: - Dateien

let home = FileManager.default.homeDirectoryForCurrentUser
let dir = home.appendingPathComponent(".claude/touchbar")
let sessionsDir = dir.appendingPathComponent("sessions")   // pro Sitzung: hook / tool / status / submit
let buttonsFile = dir.appendingPathComponent("buttons.json")
let historyFile = home.appendingPathComponent(".claude/history.jsonl")

// MARK: - Gestaltung

enum Look {
    static let accent = NSColor(srgbRed: 0.851, green: 0.467, blue: 0.341, alpha: 1) // arbeitet
    static let attention = NSColor.systemYellow                                       // braucht dich
    static let danger = NSColor.systemRed                                             // Limit / Stop
    static let done = NSColor.systemGreen
    static let primary = NSColor(white: 1, alpha: 0.92)
    static let secondary = NSColor(white: 1, alpha: 0.55)
    static let track = NSColor(white: 1, alpha: 0.16)
    static let idle = NSColor(white: 1, alpha: 0.35)

    static func text(_ size: CGFloat, _ w: NSFont.Weight = .regular) -> NSFont { .systemFont(ofSize: size, weight: w) }
    static func digits(_ size: CGFloat, _ w: NSFont.Weight = .medium) -> NSFont { .monospacedDigitSystemFont(ofSize: size, weight: w) }
    static func code(_ size: CGFloat) -> NSFont { .monospacedSystemFont(ofSize: size, weight: .regular) }

    /// Auslastung: Akzent, gelb ab 75 %, rot ab 90 %.
    static func load(_ pct: Double) -> NSColor { pct >= 90 ? danger : pct >= 75 ? attention : accent }
}

var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

// MARK: - Tastatur

enum Stroke { case key(String), text(String), pause }

let keyCodes: [String: (CGKeyCode, CGEventFlags)] = [
    "esc": (53, []), "return": (36, []), "tab": (48, []), "shift-tab": (48, .maskShift),
    "up": (126, []), "down": (125, []), "left": (123, []), "right": (124, []),
    "ctrl-c": (8, .maskControl), "ctrl-o": (31, .maskControl), "ctrl-r": (15, .maskControl),
    "ctrl-b": (11, .maskControl), "ctrl-u": (32, .maskControl), "backspace": (51, []),
]

func post(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
    for down in [true, false] {
        guard let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { continue }
        e.flags = flags
        e.post(tap: .cghidEventTap)
    }
}

/// Ein Leerzeichen als vollständiger Tastendruck, mit gesetztem Zeichen (wie typeText).
func tapSpace() {
    let u: [UniChar] = [32]
    for down in [true, false] {
        guard let e = CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: down) else { continue }
        e.flags = []
        e.keyboardSetUnicodeString(stringLength: 1, unicodeString: u)
        e.post(tap: .cghidEventTap)
    }
}

/// Tippt Unicode-Text unabhängig vom Tastaturlayout; "\n" drückt Enter.
func typeText(_ s: String) {
    for ch in s {
        if ch == "\n" { usleep(80_000); post(36); continue }
        let u = Array(String(ch).utf16)
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down) else { continue }
            e.flags = []
            e.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u)
            e.post(tap: .cghidEventTap)
        }
        usleep(4_000)
    }
}

func send(_ strokes: [Stroke]) {
    for s in strokes {
        switch s {
        case .key(let k): if let (c, f) = keyCodes[k] { post(c, f) }
        case .text(let t): typeText(t)
        case .pause: usleep(120_000)
        }
    }
}

let terminalBundles: Set<String> = [
    "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable",
    "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm", "dev.zed.Zed",
    "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf",
    "com.jetbrains.intellij", "com.jetbrains.WebStorm", "com.jetbrains.pycharm",
]
func isTerminal(_ app: NSRunningApplication?) -> Bool { terminalBundles.contains(app?.bundleIdentifier ?? "") }

// MARK: - Accessibility-Helfer (Fenster, Menüs)

func axValue(_ el: AXUIElement, _ attr: String) -> AnyObject? {
    var v: AnyObject?
    return AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success ? v : nil
}

func focusedWindow(of pid: pid_t) -> AXUIElement? {
    guard let w = axValue(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute) else { return nil }
    return (w as! AXUIElement)
}

/// Sprache: Deutsch, wenn die Systemsprache Deutsch ist, sonst Englisch.
let isGerman = Locale.preferredLanguages.first?.hasPrefix("de") ?? false
func L(_ de: String, _ en: String) -> String { isGerman ? de : en }

// MARK: - Befehle (buttons.json global, .claude/touchbar.json pro Projekt)

struct ButtonSpec: Codable {
    var title: String
    var symbol: String?
    var key: String?
    var text: String?

    var strokes: [Stroke] { (key.map { [.key($0)] } ?? []) + (text.map { [.text($0)] } ?? []) }
    var id: NSTouchBarItem.Identifier { .init("ct.cmd.\(title)|\(key ?? "")|\(text ?? "")|\(symbol ?? "")") }
}

let defaultButtons: [ButtonSpec] = [
    .init(title: L("Weiter", "Continue"), symbol: "play.fill", text: L("weiter\n", "continue\n")),
    .init(title: L("Kompakt", "Compact"), symbol: "arrow.down.right.and.arrow.up.left", text: "/compact\n"),
    .init(title: L("Neu", "New"), symbol: "square.and.pencil", text: "/clear\n"),
]

func loadSpecs(_ url: URL) -> [ButtonSpec]? {
    guard let d = try? Data(contentsOf: url) else { return nil }
    return try? JSONDecoder().decode([ButtonSpec].self, from: d)
}

// MARK: - Daten einer Sitzung

enum Phase { case idle, working, waiting, question, done }

struct Usage {
    var model: String?, effort: String?
    var ctxPct: Double?, ctxTokens: Int?, ctxSize: Int?
    var fiveH: Double?, fiveReset: Date?
    var week: Double?, weekReset: Date?
    var cost: Double?, added: Int?, removed: Int?
    var cacheWarm: Bool?

    init(_ j: [String: Any]) {
        func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
        func obj(_ v: Any?) -> [String: Any] { v as? [String: Any] ?? [:] }
        model = obj(j["model"])["display_name"] as? String
        effort = obj(j["effort"])["level"] as? String
        let cw = obj(j["context_window"])
        ctxPct = num(cw["used_percentage"])
        ctxTokens = num(cw["total_input_tokens"]).map(Int.init)
        ctxSize = num(cw["context_window_size"]).map(Int.init)
        let rl = obj(j["rate_limits"])
        func window(_ w: [String: Any]) -> (Double?, Date?) {   // abgelaufenes Fenster = 0 %
            guard let p = num(w["used_percentage"]) else { return (nil, nil) }
            let reset = num(w["resets_at"]).map { Date(timeIntervalSince1970: $0) }
            if let r = reset, r < Date() { return (0, nil) }
            return (p, reset)
        }
        (fiveH, fiveReset) = window(obj(rl["five_hour"]))
        (week, weekReset) = window(obj(rl["seven_day"]))
        let c = obj(j["cost"])
        cost = num(c["total_cost_usd"])
        added = num(c["total_lines_added"]).map(Int.init)
        removed = num(c["total_lines_removed"]).map(Int.init)
        cacheWarm = obj(j["prompt_cache"])["warm"] as? Bool
    }
}

final class Session {
    let id: String
    let firstSeen = Date()
    var cwd = ""
    var phase = Phase.idle
    var mode: String?
    var effort: String?
    var usage: Usage?
    var pendingTool: String?     // z. B. "Bash"
    var pendingText: String?     // z. B. "npm run build" oder die Frage
    var lastTool: [String: Any]?
    var lastMessage: String?
    var workingSince: Date?
    var attentionSince: Date?
    var lastChange = Date.distantPast
    var pid: pid_t = 0
    var window: AXUIElement?
    var windowApp: pid_t = 0
    var stamps: [String: Date] = [:]

    init(id: String) { self.id = id }

    var project: String { cwd.isEmpty ? "–" : (cwd as NSString).lastPathComponent }
    var needsYou: Bool { phase == .waiting || phase == .question }
}

func readJSON(_ url: URL) -> [String: Any]? {
    guard let d = try? Data(contentsOf: url) else { return nil }
    return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
}

func mtime(_ url: URL) -> Date? {
    (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
}

/// Kurzbeschreibung eines Tool-Aufrufs für die Rückfrage.
func describe(tool: String, input: [String: Any]) -> String {
    func s(_ k: String) -> String? { input[k] as? String }
    switch tool {
    case "Bash": return s("command") ?? ""
    case "Edit", "Write", "MultiEdit", "Read", "NotebookEdit":
        return s("file_path").map { ($0 as NSString).lastPathComponent } ?? ""
    case "WebFetch": return s("url").flatMap { URL(string: $0) }.map { ($0.host ?? "") + $0.path } ?? ""
    case "WebSearch": return s("query") ?? ""
    case "AskUserQuestion":
        let q = (input["questions"] as? [[String: Any]])?.first
        return q?["question"] as? String ?? ""
    default: return ""
    }
}

func toolLabel(_ tool: String) -> String {
    tool.hasPrefix("mcp__") ? (tool.components(separatedBy: "__").last ?? tool) : tool
}

func modeLabel(_ m: String?) -> String {
    switch m {
    case "acceptEdits": "Auto-Edit"
    case "plan": "Plan"
    case "bypassPermissions": "Bypass"
    case "auto": "Auto"
    case "dontAsk": L("Ohne Fragen", "Don't ask")
    case "default": "Normal"
    default: L("Modus", "Mode")
    }
}

func remaining(until d: Date) -> String {
    let m = max(0, Int(d.timeIntervalSinceNow / 60))
    if m < 60 { return L("noch \(m) min", "\(m) min left") }
    if m < 1440 { return L("noch \(m / 60) h \(m % 60 > 0 ? "\(m % 60) min" : "")", "\(m / 60) h \(m % 60 > 0 ? "\(m % 60) min" : "") left").trimmingCharacters(in: .whitespaces) }
    return L("noch \(m / 1440) T \(m % 1440 / 60) h", "\(m / 1440) d \(m % 1440 / 60) h left")
}

/// Letzte Prompts aus ~/.claude/history.jsonl (nur das Ende der Datei lesen).
func recentPrompts(session: Session?, limit: Int = 25) -> [String] {
    guard let h = try? FileHandle(forReadingFrom: historyFile) else { return [] }
    defer { try? h.close() }
    let size = (try? h.seekToEnd()) ?? 0
    try? h.seek(toOffset: size > 400_000 ? size - 400_000 : 0)
    guard let data = try? h.readToEnd(), let text = String(data: data, encoding: .utf8) else { return [] }
    var out: [String] = [], seen = Set<String>()
    for line in text.split(separator: "\n").reversed() {
        guard let j = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let p = (j["display"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty else { continue }
        if let s = session {
            let sameSession = (j["sessionId"] as? String) == s.id
            let sameProject = (j["project"] as? String) == s.cwd
            if !sameSession && !sameProject { continue }
        }
        if p.hasPrefix("/") && !p.contains(" ") { continue }   // reine Slash-Befehle auslassen
        if seen.insert(p).inserted { out.append(p) }
        if out.count >= limit { break }
    }
    return out
}

// MARK: - Views

func label(_ s: String = "", font: NSFont = Look.text(13), color: NSColor = Look.primary) -> NSTextField {
    let l = NSTextField(labelWithString: s)
    l.font = font
    l.textColor = color
    l.lineBreakMode = .byTruncatingTail
    return l
}

/// Fortschrittsring, startet oben, im Uhrzeigersinn.
final class Ring: NSView {
    private let track = CAShapeLayer(), fill = CAShapeLayer()

    init(diameter d: CGFloat = 18, line: CGFloat = 2.5) {
        super.init(frame: NSRect(x: 0, y: 0, width: d, height: d))
        wantsLayer = true
        let path = CGMutablePath()
        path.addArc(center: CGPoint(x: d / 2, y: d / 2), radius: (d - line) / 2,
                    startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi, clockwise: true)
        for (l, c) in [(track, Look.track), (fill, Look.accent)] {
            l.path = path; l.fillColor = nil; l.strokeColor = c.cgColor
            l.lineWidth = line; l.lineCap = .round
            layer?.addSublayer(l)
        }
        fill.strokeEnd = 0
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: d).isActive = true
        heightAnchor.constraint(equalToConstant: d).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }

    func set(_ fraction: Double?, color: NSColor) {
        fill.strokeColor = color.cgColor
        fill.strokeEnd = CGFloat(max(0, min(1, fraction ?? 0)))
    }
}

/// ◔ 34 % Kontext
final class Gauge: NSStackView {
    let ring = Ring()
    let value = label("–", font: Look.digits(13))
    let caption = label("", font: Look.text(11), color: Look.secondary)

    init(_ title: String) {
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 5
        caption.stringValue = title
        addArrangedSubview(ring); addArrangedSubview(value); addArrangedSubview(caption)
        setCustomSpacing(4, after: value)
    }
    required init?(coder: NSCoder) { fatalError() }

    func set(_ pct: Double?, caption text: String) {
        value.stringValue = pct.map { "\(Int($0.rounded())) %" } ?? "–"
        caption.stringValue = text
        caption.textColor = (pct ?? 0) >= 75 ? Look.load(pct!) : Look.secondary
        ring.set(pct.map { $0 / 100 }, color: Look.load(pct ?? 0))
    }
}

/// Einzeiliger Text mit fester Breite; zu lange Inhalte laufen langsam hin und her.
final class Marquee: NSView {
    private let field = label()
    private var applied: CGFloat = -100   // Überlauf, für den die Animation gerade läuft (-100 = neu aufbauen)

    init(width: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 30))
        wantsLayer = true
        layer?.masksToBounds = true
        field.lineBreakMode = .byClipping
        addSubview(field)
        translatesAutoresizingMaskIntoConstraints = false
        let c = widthAnchor.constraint(equalToConstant: width)
        c.isActive = true
        setWidth = { c.constant = $0 }
        heightAnchor.constraint(equalToConstant: 30).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }

    private var setWidth: (CGFloat) -> Void = { _ in }
    func width(_ w: CGFloat) { setWidth(w); needsLayout = true }

    var text = NSAttributedString() {
        didSet { if !text.isEqual(to: oldValue) { field.attributedStringValue = text; applied = -100; needsLayout = true } }
    }

    override func layout() {
        super.layout()
        field.sizeToFit()
        let h = field.frame.height
        field.frame = NSRect(x: 0, y: (bounds.height - h) / 2, width: field.frame.width, height: h)
        let overflow = max(0, field.frame.width - bounds.width)
        guard abs(overflow - applied) > 1 else { return }
        applied = overflow
        field.layer?.removeAnimation(forKey: "scroll")
        guard overflow > 4, !reduceMotion else {
            field.frame.size.width = min(field.frame.width, bounds.width)   // ohne Bewegung: am Ende abschneiden
            field.lineBreakMode = .byTruncatingTail
            return
        }
        field.lineBreakMode = .byClipping
        let travel = Double(overflow) / 32, hold = 1.6
        let a = CAKeyframeAnimation(keyPath: "transform.translation.x")
        let total = hold * 2 + travel * 2
        a.values = [0, 0, -overflow, -overflow, 0]
        a.keyTimes = [0, hold / total, (hold + travel) / total, (hold * 2 + travel) / total, 1].map { NSNumber(value: $0) }
        a.duration = total
        a.repeatCount = .infinity
        a.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 4)
        field.layer?.add(a, forKey: "scroll")
    }
}

/// Button zum Gedrückthalten (Push-to-Talk): meldet Finger drauf / Finger weg.
final class HoldButton: NSView {
    var onBegin: () -> Void = {}
    var onEnd: () -> Void = {}
    private let icon = NSImageView()
    private var base: NSImage?
    private var active = false

    init(symbol: String, a11y: String) {
        super.init(frame: NSRect(x: 0, y: 0, width: 52, height: 30))
        wantsLayer = true
        layer?.cornerRadius = 6
        allowedTouchTypes = .direct
        base = NSImage(systemSymbolName: symbol, accessibilityDescription: a11y)
        icon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 52), heightAnchor.constraint(equalToConstant: 30),
            icon.centerXAnchor.constraint(equalTo: centerXAnchor), icon.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityRole(.button)
        setAccessibilityLabel(a11y)
        let g = NSPressGestureRecognizer(target: self, action: #selector(pressed(_:)))
        g.allowedTouchTypes = .direct
        g.minimumPressDuration = 0
        g.allowableMovement = 1000
        addGestureRecognizer(g)
        setActive(false)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Aktiv: Akzentfläche, pulsiert (außer bei „Bewegung reduzieren“).
    func setActive(_ on: Bool) {
        active = on
        layer?.backgroundColor = (on ? Look.accent : NSColor(white: 1, alpha: 0.2)).cgColor
        // Farbe fest ins Symbol: die Touch Bar ignoriert sonst den Tint von NSImageView
        let cfg = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
            .applying(.init(paletteColors: [on ? .black : .white]))
        icon.image = base?.withSymbolConfiguration(cfg)
        layer?.removeAnimation(forKey: "pulse")
        guard on, !reduceMotion else { return }
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = 1; a.toValue = 0.65; a.duration = 0.7
        a.autoreverses = true; a.repeatCount = .infinity
        layer?.add(a, forKey: "pulse")
    }

    /// Druck-Geste ohne Mindestdauer: began = Finger drauf, ended/cancelled = Finger weg.
    @objc func pressed(_ g: NSPressGestureRecognizer) {
        switch g.state {
        case .began: onBegin()
        case .ended, .cancelled, .failed: onEnd()
        default: break
        }
    }
}

func dotImage(_ color: NSColor, selected: Bool) -> NSImage {
    NSImage(size: NSSize(width: 14, height: 14), flipped: false) { r in
        if selected {
            NSColor(white: 1, alpha: 0.85).setStroke()
            let ring = NSBezierPath(ovalIn: r.insetBy(dx: 0.75, dy: 0.75)); ring.lineWidth = 1.5; ring.stroke()
        }
        color.setFill()
        NSBezierPath(ovalIn: r.insetBy(dx: 3.5, dy: 3.5)).fill()
        return true
    }
}

func phaseColor(_ p: Phase) -> NSColor {
    switch p {
    case .working: Look.accent
    case .waiting, .question: Look.attention
    case .done: Look.done
    case .idle: Look.idle
    }
}

// MARK: - Private DFRFoundation-Funktionen

let dfr = dlopen("/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation", RTLD_NOW)
func dfrFunc<T>(_ name: String, _: T.Type) -> T? {
    guard let sym = dlsym(dfr, name) else { return nil }
    return unsafeBitCast(sym, to: T.self)
}
typealias SetPresence = @convention(c) (NSString, Bool) -> Void
typealias ShowCloseBox = @convention(c) (Bool) -> Void

// MARK: - App

extension NSTouchBarItem.Identifier {
    static let strip = Self("ct.strip"), status = Self("ct.status"), gauges = Self("ct.gauges"), sessions = Self("ct.sessions")
    static let detail = Self("ct.detail"), swipeArea = Self("ct.swipeArea"), miniOpen = Self("ct.miniOpen"), settings = Self("ct.settings"), close = Self("ct.close"), mode = Self("ct.mode"), models = Self("ct.models")
    static let allow = Self("ct.allow"), always = Self("ct.always"), deny = Self("ct.deny")
    static let up = Self("ct.up"), down = Self("ct.down"), pick = Self("ct.pick"), cancel = Self("ct.cancel")
    static let stop = Self("ct.stop"), rewind = Self("ct.rewind"), history = Self("ct.history"), mic = Self("ct.mic")
    static let scrubber = Self("ct.scrubber"), sendLine = Self("ct.send")
    static let modelTitle = Self("ct.modelTitle"), effortTitle = Self("ct.effortTitle")
    static func model(_ m: String) -> Self { Self("ct.model.\(m)") }
    static func effort(_ e: String) -> Self { Self("ct.effort.\(e)") }
}

enum BarView { case main, details, models, history }

let models: [(alias: String, title: String)] = [("opus", "Opus"), ("sonnet", "Sonnet"), ("haiku", "Haiku")]
let efforts: [(level: String, title: String)] = [("low", L("Niedrig", "Low")), ("medium", L("Mittel", "Medium")), ("high", L("Hoch", "High")), ("max", "Max")]

enum Pref {
    static var onlyInTerminal: Bool { UserDefaults.standard.object(forKey: "onlyInTerminal") as? Bool ?? true }
    static var notifyDone: Bool { UserDefaults.standard.object(forKey: "notifyDone") as? Bool ?? true }
    static var soundDone: Bool { UserDefaults.standard.object(forKey: "soundDone") as? Bool ?? false }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSTouchBarDelegate,
    NSScrubberDataSource, NSScrubberDelegate, NSScrubberFlowLayoutDelegate, UNUserNotificationCenterDelegate {

    let bar = NSTouchBar()
    let miniBar = NSTouchBar()
    let miniButton = NSButton(title: "Claude", target: nil, action: nil)
    var stripButton: NSButton!
    var menuBarItem: NSStatusItem!
    var lastTerminal: NSRunningApplication?

    var sessions: [String: Session] = [:]
    var order: [Session] { sessions.values.sorted { $0.firstSeen < $1.firstSeen } }
    var pinnedID: String?
    var view = BarView.main
    var globalButtons: [ButtonSpec] = []
    var projectButtons: [String: (Date?, [ButtonSpec])] = [:]   // cwd → (mtime, Befehle)
    var commands: [NSTouchBarItem.Identifier: ButtonSpec] = [:]
    var prompts: [String] = []
    var trusted = AXIsProcessTrusted()
    var manualOpen = false
    var hideWork: DispatchWorkItem?

    // dauerhafte Views
    let statusBox = NSStackView()
    let dots = NSStackView()
    let dot = NSView()
    let statusText = Marquee(width: 170)
    let ctxGauge = Gauge(L("Kontext", "Context")), fiveGauge = Gauge("5h"), weekGauge = Gauge(L("Woche", "Week"))
    let costLabel = label("", font: Look.digits(13))
    let detailText = label("", font: Look.text(12), color: Look.secondary)
    let scrubber = NSScrubber()
    var modeButton: NSButton?
    var compactButton: NSButton?
    var modelButtons: [String: NSButton] = [:], effortButtons: [String: NSButton] = [:]

    var current: Session? {
        let all = order
        if let s = all.filter(\.needsYou).max(by: { ($0.attentionSince ?? .distantPast) < ($1.attentionSince ?? .distantPast) }) { return s }
        if let p = pinnedID, let s = sessions[p] { return s }
        return all.max { $0.lastChange < $1.lastChange }
    }

    // MARK: Start

    func applicationDidFinishLaunching(_ n: Notification) {
        try? FileManager.default.createDirectory(at: sessionsDir, withIntermediateDirectories: true)
        Setup.installScripts()
        if !Setup.connected { DispatchQueue.main.async { [weak self] in self?.openSettings() } }
        for old in ["hook.json", "status.json", "state"] { try? FileManager.default.removeItem(at: dir.appendingPathComponent(old)) }
        loadGlobalButtons()
        if !trusted {   // nur einmal beim Start fragen
            _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        }
        UNUserNotificationCenter.current().delegate = self
        NotificationCenter.default.addObserver(forName: .ctCommandsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.loadGlobalButtons(); self?.render()
        }
        NotificationCenter.default.addObserver(forName: .ctPrefsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.updatePresence()
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let self, let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            if isTerminal(app) { self.lastTerminal = app }
            self.manualOpen = false
            self.updatePresence()
        }
        if isTerminal(NSWorkspace.shared.frontmostApplication) { lastTerminal = NSWorkspace.shared.frontmostApplication }

        buildViews()
        setupMenuBar()
        setupControlStrip()
        poll()
        render()
        updatePresence(force: true)
        // Nur zum Testen: `defaults write de.anton.claudetouch debugView details|models|history`
        switch UserDefaults.standard.string(forKey: "debugView") {
        case "details": openDetails()
        case "models": openModels()
        case "history": openHistory()
        case "hidden": hideBar()
        case let v? where v.hasPrefix("settings"):
            openSettings()
            settingsModel?.tab = Int(v.dropFirst(9)) ?? 0
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.snapshotSettings() }
        default: break
        }
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.poll() }
    }

    func buildViews() {
        bar.delegate = self
        miniBar.delegate = self
        miniBar.defaultItemIdentifiers = [.miniOpen]
        miniButton.target = self
        miniButton.action = #selector(openFromStrip)
        miniButton.imagePosition = .imageLeading
        miniButton.font = Look.digits(13)
        miniButton.setAccessibilityLabel(L("Claude-Leiste öffnen", "Open Claude bar"))

        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.widthAnchor.constraint(equalToConstant: 8).isActive = true
        dot.heightAnchor.constraint(equalToConstant: 8).isActive = true

        dots.spacing = 0
        statusBox.setViews([dot, statusText], in: .leading)
        statusBox.spacing = 7
        statusBox.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 6)
        statusBox.wantsLayer = true
        statusBox.layer?.cornerRadius = 6
        tappable(statusBox, #selector(focusCurrent))
        swipeable(statusBox)

        detailText.widthAnchor.constraint(lessThanOrEqualToConstant: 600).isActive = true

        scrubber.register(NSScrubberTextItemView.self, forItemIdentifier: .init("p"))
        scrubber.mode = .free
        scrubber.selectionBackgroundStyle = .roundedBackground
        scrubber.showsAdditionalContentIndicators = true
        let flow = NSScrubberFlowLayout(); flow.itemSpacing = 6
        scrubber.scrubberLayout = flow
        scrubber.dataSource = self
        scrubber.delegate = self
        scrubber.translatesAutoresizingMaskIntoConstraints = false
        scrubber.widthAnchor.constraint(equalToConstant: 760).isActive = true
    }

    func loadGlobalButtons() {
        let raw = (try? String(contentsOf: buttonsFile, encoding: .utf8)) ?? ""
        if raw.isEmpty || raw.contains("\"■ Stop\"") {   // alte v1-Belegung ersetzen
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
            try? enc.encode(defaultButtons).write(to: buttonsFile)
        }
        globalButtons = loadSpecs(buttonsFile) ?? defaultButtons
    }

    /// Projekt-Befehle aus <projekt>/.claude/touchbar.json, neu gelesen, wenn die Datei sich ändert.
    func buttons(for s: Session?) -> [ButtonSpec] {
        guard let cwd = s?.cwd, !cwd.isEmpty else { return globalButtons }
        let url = URL(fileURLWithPath: cwd).appendingPathComponent(".claude/touchbar.json")
        let t = mtime(url)
        if projectButtons[cwd]?.0 != t { projectButtons[cwd] = (t, loadSpecs(url) ?? []) }
        let project = projectButtons[cwd]?.1 ?? []
        let titles = Set(project.map(\.title))
        return project + globalButtons.filter { !titles.contains($0.title) }
    }

    // MARK: Daten lesen

    func poll() {
        var changed = false
        let files = (try? FileManager.default.contentsOfDirectory(atPath: sessionsDir.path)) ?? []
        // tool/status vor hook lesen, damit eine Rückfrage ihren Befehl schon kennt
        let rank = ["tool.json": 0, "status.json": 1, "submit": 2, "hook.json": 3]
        let sorted = files.sorted { (rank[$0.split(separator: ".", maxSplits: 1).last.map(String.init) ?? ""] ?? 9)
                                  < (rank[$1.split(separator: ".", maxSplits: 1).last.map(String.init) ?? ""] ?? 9) }
        for f in sorted where !f.hasPrefix(".") {
            let parts = f.split(separator: ".", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            let (id, kind) = (parts[0], parts[1])
            let url = sessionsDir.appendingPathComponent(f)
            guard let t = mtime(url) else { continue }
            let s = sessions[id] ?? Session(id: id)
            guard s.stamps[kind] != t else { continue }
            s.stamps[kind] = t
            if sessions[id] == nil {
                if kind == "hook.json", t < Date().addingTimeInterval(-12 * 3600) { continue }   // uralte Reste ignorieren
                sessions[id] = s
            }
            changed = true
            switch kind {
            case "hook.json": if let j = readJSON(url) { applyHook(j, to: s) }
            case "tool.json": s.lastTool = readJSON(url)
            case "status.json":
                if let j = readJSON(url) {
                    s.usage = Usage(j)
                    if s.lastChange == .distantPast { s.lastChange = t }   // auch Sitzungen ohne Hook-Event altern und verschwinden
                    if s.cwd.isEmpty, let c = j["cwd"] as? String { s.cwd = c }
                }
            case "submit": captureWindow(for: s)
            default: break
            }
        }
        if prune() { changed = true }

        let t = AXIsProcessTrusted()
        if t != trusted { trusted = t; changed = true }
        if changed { render() } else if current?.phase == .working { renderStatus() }   // Laufzeit tickt
    }

    /// Beendete Sitzungen entfernen (SessionEnd, Prozess weg oder 12 h still).
    func prune() -> Bool {
        var removed = false
        for s in sessions.values {
            let dead = s.pid > 0 && kill(s.pid, 0) != 0 && errno == ESRCH
            let stale = s.lastChange < Date().addingTimeInterval(-12 * 3600) && s.lastChange != .distantPast
            if dead || stale {
                sessions[s.id] = nil
                for k in ["hook.json", "tool.json", "status.json", "submit"] {
                    try? FileManager.default.removeItem(at: sessionsDir.appendingPathComponent("\(s.id).\(k)"))
                }
                removed = true
            }
        }
        if let p = pinnedID, sessions[p] == nil { pinnedID = nil }
        return removed
    }

    func applyHook(_ j: [String: Any], to s: Session) {
        if let cwd = j["cwd"] as? String { s.cwd = cwd }
        if let m = j["permission_mode"] as? String { s.mode = m }
        if let e = (j["effort"] as? [String: Any])?["level"] as? String { s.effort = e }
        if let p = (j["ct_pid"] as? NSNumber)?.int32Value, p > 1 { s.pid = p }
        let message = j["message"] as? String ?? ""
        let next: Phase
        switch j["hook_event_name"] as? String ?? "" {
        case "UserPromptSubmit", "PostToolUse":
            next = .working
        case "PreToolUse":
            let tool = j["tool_name"] as? String ?? ""
            if tool == "AskUserQuestion" {
                next = .question
                s.pendingTool = nil
                s.pendingText = describe(tool: tool, input: j["tool_input"] as? [String: Any] ?? [:])
            } else {
                next = .working
            }
        case "Notification":
            let idle = (j["notification_type"] as? String) == "idle_prompt" || message.contains("waiting for your input")
            if idle {
                next = .done
            } else {
                next = .waiting
                let tool = s.lastTool?["tool_name"] as? String
                    ?? message.range(of: "to use ").map { String(message[$0.upperBound...]) } ?? ""
                s.pendingTool = toolLabel(tool)
                s.pendingText = describe(tool: tool, input: s.lastTool?["tool_input"] as? [String: Any] ?? [:])
            }
        case "Stop":
            next = .done
            s.lastMessage = j["last_assistant_message"] as? String
        case "SessionStart": next = .idle
        case "SessionEnd":
            s.pid = 0
            s.lastChange = .distantPast
            sessions[s.id] = nil
            for k in ["hook.json", "tool.json", "status.json", "submit"] {
                try? FileManager.default.removeItem(at: sessionsDir.appendingPathComponent("\(s.id).\(k)"))
            }
            return
        default: return
        }
        setPhase(next, for: s, fromHook: true)
    }

    func setPhase(_ next: Phase, for s: Session, fromHook: Bool = false) {
        let before = s.phase
        if next == .working, before != .working { s.workingSince = Date() }
        if next != .working { s.workingSince = nil }
        if next == .waiting || next == .question {
            if !s.needsYou { s.attentionSince = Date() }
        } else {
            s.attentionSince = nil
            s.pendingText = nil; s.pendingTool = nil
        }
        s.phase = next
        s.lastChange = Date()

        if s.needsYou {
            view = .main
            if before != next { updatePresence(force: true) }   // Rückfrage: Leiste nach vorne
        } else if fromHook, next == .done, before == .working {
            finished(s)
        } else if before == .waiting || before == .question {
            updatePresence()
        }
    }

    /// Merkt sich beim Abschicken eines Prompts das Terminalfenster dieser Sitzung.
    func captureWindow(for s: Session) {
        guard trusted, let app = NSWorkspace.shared.frontmostApplication, isTerminal(app),
              let w = focusedWindow(of: app.processIdentifier) else { return }
        s.window = w
        s.windowApp = app.processIdentifier
    }

    // MARK: Fertig-Hinweis

    func finished(_ s: Session) {
        let away = !isTerminal(NSWorkspace.shared.frontmostApplication)
        guard away else { return }
        // Leiste kurz zeigen und grün aufleuchten lassen (nicht, wenn du sie weggewischt hast)
        if !mini {
            present()
            flash(Look.done)
            scheduleHide(after: 4)
        }

        guard Pref.notifyDone else { if Pref.soundDone { NSSound(named: "Glass")?.play() }; return }
        let c = UNUserNotificationCenter.current()
        c.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            guard ok else { return }
            let n = UNMutableNotificationContent()
            n.title = L("Claude ist fertig · \(s.project)", "Claude is done · \(s.project)")
            if let m = s.lastMessage?.trimmingCharacters(in: .whitespacesAndNewlines), !m.isEmpty {
                n.body = String(m.prefix(180))
            }
            if Pref.soundDone { n.sound = .default }
            n.userInfo = ["session": s.id]
            c.add(UNNotificationRequest(identifier: "done-\(s.id)", content: n, trigger: nil))
        }
    }

    func flash(_ color: NSColor) {
        guard let l = statusBox.layer else { return }
        let a = CABasicAnimation(keyPath: "backgroundColor")
        a.fromValue = color.withAlphaComponent(0.4).cgColor
        a.toValue = NSColor.clear.cgColor
        a.duration = reduceMotion ? 0.01 : 1.4
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        l.add(a, forKey: "flash")
    }

    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }

    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        if let id = r.notification.request.content.userInfo["session"] as? String, let s = sessions[id] {
            DispatchQueue.main.async { self.pinnedID = id; self.focus(s); self.render() }
        }
        done()
    }

    // MARK: Ein- und Ausblenden

    func present() {
        hideWork?.cancel()
        NSTouchBar.minimizeSystemModalTouchBar(miniBar)
        NSTouchBar.presentSystemModalTouchBar(bar, placement: 1, systemTrayItemIdentifier: .strip)
    }

    /// Mini-Leiste: nur der Claude-Knopf links, die normale Control Strip bleibt rechts sichtbar.
    func presentMini() {
        hideWork?.cancel()
        NSTouchBar.minimizeSystemModalTouchBar(bar)
        NSTouchBar.presentSystemModalTouchBar(miniBar, placement: 0, systemTrayItemIdentifier: .strip)
    }

    func minimize() {
        NSTouchBar.minimizeSystemModalTouchBar(bar)
        NSTouchBar.minimizeSystemModalTouchBar(miniBar)
    }

    func scheduleHide(after seconds: Double) {
        hideWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.updatePresence() }
        hideWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    /// Sichtbar, wenn ein Terminal vorne ist, Claude dich braucht oder du die Leiste selbst geöffnet hast.
    func updatePresence(force: Bool = false) {
        let needsYou = sessions.values.contains(where: \.needsYou)
        let here = !Pref.onlyInTerminal || manualOpen || isTerminal(NSWorkspace.shared.frontmostApplication)
        // Eine Rückfrage zeigt immer die volle Leiste; sonst je nach Wahl voll oder mini.
        if needsYou { present() } else if here { mini ? presentMini() : present() } else { minimize() }
        _ = force
    }

    @objc func openFromStrip() {
        mini = false
        manualOpen = true
        present()
    }

    /// Mini-Leiste gewählt (per Wischen); bleibt so, bis du auf den Claude-Knopf tippst.
    var mini = false

    @objc func hideBar() {
        mini = true
        updatePresence()
    }

    /// Wischen nach links oder rechts blendet die Leiste aus (normale Touch Bar mit Control Strip kommt zurück).
    @objc func swiped(_ g: NSPanGestureRecognizer) {
        guard g.state == .ended, abs(g.translation(in: g.view).x) > 40 else { return }
        hideBar()
    }

    func swipeable(_ v: NSView) {
        let g = NSPanGestureRecognizer(target: self, action: #selector(swiped(_:)))
        g.allowedTouchTypes = .direct
        v.addGestureRecognizer(g)
    }

    // MARK: Darstellung

    func layout() -> [NSTouchBarItem.Identifier] {
        let ids = baseLayout()
        return order.count >= 2 && ids.first == .status ? [.sessions] + ids : ids
    }

    func baseLayout() -> [NSTouchBarItem.Identifier] {
        let s = current
        switch view {
        case .details: return [.status, .detail, .flexibleSpace, .models, .settings, .close]
        case .models:
            return [.close, .modelTitle] + models.map { .model($0.alias) } + [.fixedSpaceLarge, .effortTitle] + efforts.map { .effort($0.level) }
        case .history: return [.close, .scrubber, .flexibleSpace, .sendLine]
        case .main: break
        }
        switch s?.phase ?? .idle {
        case .waiting: return [.status, .swipeArea, .allow, .always, .deny]
        case .question: return [.status, .swipeArea, .up, .down, .pick, .cancel]
        case .working: return [.status, .gauges, .swipeArea, .stop, .mic, .fixedSpaceSmall, .mode]
        case .idle, .done:
            let cmds = buttons(for: s)
            commands = Dictionary(cmds.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            return [.status, .gauges, .swipeArea] + cmds.map(\.id) + [.history, .mic, .rewind, .fixedSpaceSmall, .mode]
        }
    }

    func render() {
        let s = current
        renderStatus()
        renderDots()

        let u = s?.usage
        let hm = DateFormatter(); hm.dateFormat = "HH:mm"
        let wd = DateFormatter(); wd.locale = Locale(identifier: isGerman ? "de_DE" : "en_US"); wd.dateFormat = "EEEEEE"
        ctxGauge.set(u?.ctxPct, caption: L("Kontext", "Context"))
        // Reset nur unter dem Ring, wenn es knapp wird (ab 75 %), sonst in den Details
        let fiveCap = u?.fiveReset.flatMap { (u!.fiveH ?? 0) >= 75 ? "5h · \(remaining(until: $0))" : nil } ?? "5h"
        let weekCap = u?.weekReset.flatMap { (u!.week ?? 0) >= 75 ? L("Woche · \(remaining(until: $0))", "Week · \(remaining(until: $0))") : nil } ?? L("Woche", "Week")
        resetLine = [u?.fiveReset.map { L("5h-Reset \(hm.string(from: $0))", "5h reset \(hm.string(from: $0))") }, u?.weekReset.map { L("Woche \(wd.string(from: $0).replacingOccurrences(of: ".", with: ""))", "Week \(wd.string(from: $0).replacingOccurrences(of: ".", with: ""))") }]
            .compactMap { $0 }.joined(separator: " · ")
        fiveGauge.set(u?.fiveH, caption: fiveCap)
        weekGauge.set(u?.week, caption: weekCap)
        fiveGauge.isHidden = u?.fiveH == nil
        weekGauge.isHidden = u?.week == nil
        // Ohne Abo-Limits (API-Key): Kosten der Sitzung statt Limits zeigen
        costLabel.stringValue = u?.cost.map { String(format: "$%.2f", $0) } ?? ""
        costLabel.isHidden = u?.fiveH != nil || u?.cost == nil

        compactButton?.bezelColor = (u?.ctxPct ?? 0) >= 70 ? Look.load(u!.ctxPct!).withAlphaComponent(0.6) : nil
        modeButton?.title = modeLabel(s?.mode)

        let model = (u?.model ?? "").lowercased(), effort = s?.effort ?? u?.effort
        for (alias, b) in modelButtons { b.bezelColor = model.contains(alias) ? Look.accent.withAlphaComponent(0.55) : nil }
        for (level, b) in effortButtons { b.bezelColor = effort == level ? Look.accent.withAlphaComponent(0.55) : nil }

        detailText.attributedStringValue = detailLine(s)
        let ids = layout()
        if bar.defaultItemIdentifiers != ids { bar.defaultItemIdentifiers = ids }
        updateIcons()
    }

    var resetLine = ""
    var renderQueued = false
    func scheduleRender() {
        guard !renderQueued else { return }
        renderQueued = true
        DispatchQueue.main.async { self.renderQueued = false; self.render() }
    }

    func renderStatus() {
        let s = current
        var color = phaseColor(s?.phase ?? .idle)
        var title: String, sub: String?, code: String?
        switch s?.phase {
        case nil: (title, sub) = (L("Keine Sitzung", "No session"), L("claude starten", "start claude"))
        case .idle?: (title, sub) = (L("Bereit", "Ready"), s!.project)
        case .done?: (title, sub) = (L("Fertig", "Done"), s!.project)
        case .question?: (title, sub) = (L("Frage", "Question"), s!.pendingText ?? s!.project)
        case .waiting?: (title, sub, code) = (L("Freigabe", "Approval"), s!.pendingTool, s!.pendingText)
        case .working?:
            let t = Int(Date().timeIntervalSince(s!.workingSince ?? Date()))
            (title, sub) = (L("Arbeitet \(t / 60):\(String(format: "%02d", t % 60))", "Working \(t / 60):\(String(format: "%02d", t % 60))"), s!.project)
        }
        if s == nil { color = Look.idle }
        if !trusted { (color, title, sub, code) = (Look.attention, L("Zugriff fehlt", "Access missing"), L("hier tippen", "tap here"), nil) }

        let a = NSMutableAttributedString(string: title, attributes: [.font: Look.digits(13), .foregroundColor: Look.primary])
        if let sub, !sub.isEmpty { a.append(NSAttributedString(string: "  \(sub)", attributes: [.font: Look.text(12), .foregroundColor: Look.secondary])) }
        if let code, !code.isEmpty {
            let oneLine = code.replacingOccurrences(of: "\n", with: " ⏎ ")
            a.append(NSAttributedString(string: "  \(oneLine)", attributes: [.font: Look.code(12), .foregroundColor: Look.primary]))
        }
        statusText.text = a
        miniButton.image = dotImage(color, selected: false)
        miniButton.title = s == nil ? "Claude" : "Claude · \(title)"
        // Bei Rückfragen bekommt der Inhalt den Platz der Ringe
        statusText.width((s?.needsYou ?? false) && trusted && view == .main ? 520 : 170)
        dot.layer?.backgroundColor = color.cgColor

        let pulse = s?.phase == .working && !reduceMotion
        if pulse, dot.layer?.animation(forKey: "pulse") == nil {
            let p = CABasicAnimation(keyPath: "opacity")
            p.fromValue = 1; p.toValue = 0.3; p.duration = 0.9
            p.autoreverses = true; p.repeatCount = .infinity
            p.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            dot.layer?.add(p, forKey: "pulse")
        } else if !pulse {
            dot.layer?.removeAnimation(forKey: "pulse")
        }
    }

    /// Ein Punkt pro Sitzung (erst ab zwei Sitzungen); der Ring markiert die angezeigte.
    func renderDots() {
        let all = order
        dot.isHidden = all.count >= 2
        // Nur bei geänderter Anzahl neu aufbauen, sonst laufende Tipps nicht unterbrechen
        if dots.arrangedSubviews.count != all.count {
            dots.arrangedSubviews.forEach { $0.removeFromSuperview() }
            for i in all.indices {
                let b = NSButton(image: NSImage(), target: self, action: #selector(selectSession(_:)))
                b.isBordered = false
                b.tag = i
                b.translatesAutoresizingMaskIntoConstraints = false
                b.widthAnchor.constraint(equalToConstant: 30).isActive = true
                dots.addArrangedSubview(b)
            }
        }
        let cur = current?.id
        for (b, s) in zip(dots.arrangedSubviews.compactMap { $0 as? NSButton }, all) {
            b.image = dotImage(phaseColor(s.phase), selected: s.id == cur)
            b.setAccessibilityLabel(L("Sitzung \(s.project)", "Session \(s.project)"))
        }
    }

    func detailLine(_ s: Session?) -> NSAttributedString {
        guard let u = s?.usage else {
            return NSAttributedString(string: L("Noch keine Daten. Sie kommen mit der ersten Antwort von Claude.", "No data yet. It arrives with Claude's first reply."),
                                      attributes: [.font: Look.text(12), .foregroundColor: Look.secondary])
        }
        func k(_ n: Int) -> String { n >= 1000 ? "\(n / 1000)k" : "\(n)" }
        var parts: [(String, String)] = []
        if let m = u.model { parts.append((m, s?.effort ?? u.effort ?? "")) }
        if let t = u.ctxTokens, let size = u.ctxSize { parts.append(("\(k(t)) / \(k(size))", "Tokens")) }
        if let a = u.added, let r = u.removed { parts.append(("+\(a) −\(r)", L("Zeilen", "Lines"))) }
        if let c = u.cost { parts.append((String(format: "$%.2f", c), L("Kosten", "Cost"))) }
        if let w = u.cacheWarm { parts.append((w ? "warm" : L("kalt", "cold"), "Cache")) }
        if !resetLine.isEmpty { parts.append((resetLine, "")) }
        let out = NSMutableAttributedString()
        for (i, p) in parts.enumerated() {
            if i > 0 { out.append(NSAttributedString(string: "     ")) }
            out.append(NSAttributedString(string: p.0, attributes: [.font: Look.digits(13), .foregroundColor: Look.primary]))
            if !p.1.isEmpty { out.append(NSAttributedString(string: " \(p.1)", attributes: [.font: Look.text(12), .foregroundColor: Look.secondary])) }
        }
        return out
    }

    func updateIcons() {
        let needsYou = sessions.values.contains(where: \.needsYou)
        let working = sessions.values.contains { $0.phase == .working }
        stripButton?.contentTintColor = needsYou ? Look.attention : working ? Look.accent : nil
        menuBarItem?.button?.image = symbol(needsYou ? "exclamationmark.bubble.fill" : "sparkle", "ClaudeTouch")
    }

    // MARK: Touch Bar

    func setupControlStrip() {
        stripButton = NSButton(image: symbol("sparkle", "Claude"), target: self, action: #selector(openFromStrip))
        let item = NSCustomTouchBarItem(identifier: .strip)
        item.view = stripButton
        NSTouchBarItem.addSystemTrayItem(item)
        dfrFunc("DFRElementSetControlStripPresenceForIdentifier", SetPresence.self)?(NSTouchBarItem.Identifier.strip.rawValue as NSString, true)
        dfrFunc("DFRSystemModalShowsCloseBoxWhenFrontMost", ShowCloseBox.self)?(false)
    }

    func symbol(_ name: String, _ desc: String) -> NSImage {
        let img = NSImage(systemSymbolName: name, accessibilityDescription: desc) ?? NSImage()
        img.isTemplate = true
        return img
    }

    func button(_ title: String, _ sym: String?, tint: NSColor? = nil, bezel: NSColor? = nil,
                action: Selector, tag: Int = 0, a11y: String? = nil) -> NSButton {
        let b: NSButton
        if let sym {
            b = NSButton(title: title, image: symbol(sym, a11y ?? title), target: self, action: action)
            b.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        } else {
            b = NSButton(title: title, target: self, action: action)
        }
        b.font = Look.text(13, .medium)
        b.contentTintColor = tint
        b.bezelColor = bezel
        b.tag = tag
        if let a11y { b.setAccessibilityLabel(a11y) }
        return b
    }

    func narrow(_ b: NSButton, _ w: CGFloat = 52) -> NSButton {
        b.translatesAutoresizingMaskIntoConstraints = false
        b.widthAnchor.constraint(equalToConstant: w).isActive = true
        return b
    }

    func tappable(_ v: NSView, _ sel: Selector) {
        let g = NSClickGestureRecognizer(target: self, action: sel)
        g.allowedTouchTypes = .direct
        v.addGestureRecognizer(g)
    }

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier id: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        let item = NSCustomTouchBarItem(identifier: id)
        switch id {
        case .status: item.view = statusBox
        case .miniOpen: item.view = miniButton
        case .sessions: item.view = dots
        case .gauges:
            let s = NSStackView(views: [ctxGauge, fiveGauge, weekGauge, costLabel])
            s.spacing = 12
            tappable(s, #selector(openDetails))
            swipeable(s)
            item.view = s
        case .swipeArea:
            let v = NSView()
            v.translatesAutoresizingMaskIntoConstraints = false
            v.widthAnchor.constraint(greaterThanOrEqualToConstant: 12).isActive = true
            v.setContentHuggingPriority(.init(1), for: .horizontal)   // nimmt den freien Platz ein
            swipeable(v)
            item.view = v
        case .detail: item.view = detailText
        case .close: item.view = narrow(button("", "xmark", action: #selector(backToMain), a11y: L("Schließen", "Close")))
        case .models: item.view = button(L("Modell", "Model"), "cpu", action: #selector(openModels))
        case .settings: item.view = narrow(button("", "gearshape", action: #selector(openSettings), a11y: L("Einstellungen", "Settings")))
        case .mode:
            let b = button(modeLabel(current?.mode), "switch.2", action: #selector(tap(_:)), tag: 100)
            modeButton = b
            item.view = b
        case .history: item.view = narrow(button("", "clock.arrow.circlepath", action: #selector(openHistory), a11y: L("Verlauf", "History")))
        case .mic:
            let h = HoldButton(symbol: "mic.fill", a11y: L("Gedrückt halten zum Sprechen", "Hold to talk"))
            h.onBegin = { [weak self, weak h] in self?.startTalking(h) }
            h.onEnd = { [weak self, weak h] in self?.stopTalking(h) }
            item.view = h
        case .rewind: item.view = narrow(button("", "arrow.uturn.backward", action: #selector(tap(_:)), tag: 9, a11y: L("Zurückspulen", "Rewind")))

        case .allow: item.view = button(L("Erlauben", "Allow"), "checkmark", tint: .black, bezel: Look.attention, action: #selector(tap(_:)), tag: 1)
        case .always: item.view = button(L("Immer", "Always"), "checkmark.circle", action: #selector(tap(_:)), tag: 2)
        case .deny: item.view = button(L("Ablehnen", "Deny"), "xmark", action: #selector(tap(_:)), tag: 3)
        case .up: item.view = narrow(button("", "chevron.up", action: #selector(tap(_:)), tag: 4, a11y: L("Hoch", "Up")))
        case .down: item.view = narrow(button("", "chevron.down", action: #selector(tap(_:)), tag: 5, a11y: L("Runter", "Down")))
        case .pick: item.view = button(L("Auswählen", "Select"), "return", tint: .black, bezel: Look.attention, action: #selector(tap(_:)), tag: 6)
        case .cancel: item.view = button(L("Abbrechen", "Cancel"), "xmark", action: #selector(tap(_:)), tag: 7)
        case .stop: item.view = button("Stop", "stop.fill", tint: Look.danger, action: #selector(tap(_:)), tag: 8)

        case .scrubber: item.view = scrubber
        case .sendLine: item.view = button(L("Senden", "Send"), "return", action: #selector(sendLine))
        case .modelTitle: item.view = label(L("Modell", "Model"), font: Look.text(12), color: Look.secondary)
        case .effortTitle: item.view = label("Effort", font: Look.text(12), color: Look.secondary)

        default:
            let raw = id.rawValue
            if raw.hasPrefix("ct.model.") {
                let alias = String(raw.dropFirst(9))
                let b = button(models.first { $0.alias == alias }?.title ?? alias, nil, action: #selector(chooseModel(_:)))
                b.identifier = .init(alias)
                modelButtons[alias] = b
                item.view = b
            } else if raw.hasPrefix("ct.effort.") {
                let level = String(raw.dropFirst(10))
                let b = button(efforts.first { $0.level == level }?.title ?? level, nil, action: #selector(chooseEffort(_:)))
                b.identifier = .init(level)
                effortButtons[level] = b
                item.view = b
            } else if let spec = commands[id] {
                let b = button(spec.title, spec.symbol, action: #selector(runCommand(_:)))
                b.identifier = .init(raw)
                if spec.text?.hasPrefix("/compact") == true { compactButton = b }
                item.view = b
            } else {
                return nil
            }
        }
        scheduleRender()   // neue Views mit aktuellen Werten füllen, außerhalb des Touch-Bar-Aufbaus
        return item
    }

    // MARK: Aktionen

    @objc func tap(_ sender: NSButton) {
        guard let s = current else { NSSound.beep(); return }
        var strokes: [Stroke] = []
        var after: Phase?
        switch sender.tag {
        case 1: strokes = [.key("return")]; after = .working        // Erlauben
        case 2: strokes = [.text("2")]; after = .working            // Immer erlauben
        case 3: strokes = [.key("esc")]; after = .done              // Ablehnen
        case 4: strokes = [.key("up")]
        case 5: strokes = [.key("down")]
        case 6: strokes = [.key("return")]; after = .working        // Auswahl bestätigen
        case 7: strokes = [.key("esc")]; after = .done
        case 8: strokes = [.key("esc")]; after = .done              // Stop
        case 9: strokes = [.key("esc"), .pause, .key("esc")]        // Zurückspulen-Menü
        case 100:
            strokes = [.key("shift-tab")]
            s.mode = nil   // unbekannt, bis Claude den neuen Modus meldet
        default: return
        }
        deliver(strokes, to: s) { [weak self] in
            if let after { self?.setPhase(after, for: s) }   // sofort umschalten; der nächste Hook korrigiert
            self?.render()
        }
    }

    @objc func runCommand(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, let spec = commands[.init(raw)], let s = current else { return }
        deliver(spec.strokes, to: s) { [weak self] in
            if spec.text?.hasSuffix("\n") == true { self?.setPhase(.working, for: s) }
            self?.render()
        }
    }

    @objc func chooseModel(_ sender: NSButton) {
        guard let alias = sender.identifier?.rawValue, let s = current else { return }
        deliver([.text("/model \(alias)\n")], to: s) { [weak self] in self?.backToMain() }
    }

    @objc func chooseEffort(_ sender: NSButton) {
        guard let level = sender.identifier?.rawValue, let s = current else { return }
        s.effort = level
        deliver([.text("/effort \(level)\n")], to: s) { [weak self] in self?.backToMain() }
    }

    // MARK: Sprechen (Claude Codes Sprachmodus, Leertaste gehalten)

    var talking = false
    var talkTimer: Timer?

    /// Ist Claudes Sprachmodus in den Einstellungen an?
    var voiceEnabled: Bool {
        let j = readJSON(home.appendingPathComponent(".claude/settings.json")) ?? [:]
        if let v = (j["voice"] as? [String: Any])?["enabled"] as? Bool { return v }
        return j["voiceEnabled"] as? Bool ?? false
    }

    func startTalking(_ h: HoldButton?) {
        guard let s = current, !talking else { return }
        guard voiceEnabled else {
            // Erstes Mal: Claude Code schaltet den Sprachmodus selbst ein (prüft Login und Mikrofon).
            deliver([.text("/voice hold\n")], to: s) { [weak self] in self?.flash(Look.accent) }
            return
        }
        talking = true
        h?.setActive(true)
        deliver([], to: s) { [weak self] in
            guard let self, self.talking else { return }
            // Claude Code erkennt „Leertaste gehalten“ an einer Folge von Leerzeichen mit < 120 ms Abstand
            // (ab 5 startet die Aufnahme, 120 ms Pause = losgelassen). Also: alle 40 ms ein Leerzeichen.
            tapSpace()
            let t = Timer(timeInterval: 0.04, repeats: true) { _ in tapSpace() }
            RunLoop.main.add(t, forMode: .common)   // läuft auch, während der Finger auf der Touch Bar liegt
            self.talkTimer = t
        }
    }

    func stopTalking(_ h: HoldButton?) {
        guard talking else { return }
        talking = false
        talkTimer?.invalidate()
        talkTimer = nil
        h?.setActive(false)
    }

    @objc func sendLine() {
        guard let s = current else { return }
        deliver([.key("return")], to: s) { [weak self] in
            self?.setPhase(.working, for: s)
            self?.backToMain()
        }
    }

    /// Holt das Fenster der Sitzung nach vorne (falls nötig) und schickt dann die Tasten.
    func deliver(_ strokes: [Stroke], to s: Session, then done: @escaping () -> Void) {
        guard trusted else { openAccessibilitySettings(); return }
        let front = NSWorkspace.shared.frontmostApplication
        let inPlace: Bool = {
            guard isTerminal(front) else { return false }
            guard let w = s.window, s.windowApp == front?.processIdentifier else { return s.window == nil }
            guard let f = focusedWindow(of: s.windowApp) else { return false }
            return CFEqual(f, w)
        }()
        if inPlace {
            send(strokes); done()
        } else if focus(s) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { send(strokes); done() }
        } else {
            NSSound.beep()
        }
    }

    @discardableResult
    func focus(_ s: Session) -> Bool {
        if let w = s.window, let app = NSRunningApplication(processIdentifier: s.windowApp), !app.isTerminated {
            app.activate()
            AXUIElementPerformAction(w, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(w, kAXMainAttribute as CFString, kCFBooleanTrue)
            return true
        }
        if let t = lastTerminal, !t.isTerminated { t.activate(); return true }
        return false
    }

    var lastDotTap: (id: String, at: Date)?

    /// Einfacher Tipp: Sitzung anzeigen. Doppeltipp (< 0,4 s, gleicher Punkt): ihren Chat im Terminal öffnen.
    @objc func selectSession(_ sender: NSButton) {
        let all = order
        guard all.indices.contains(sender.tag) else { return }
        let s = all[sender.tag]
        if let last = lastDotTap, last.id == s.id, Date().timeIntervalSince(last.at) < 0.4 {
            lastDotTap = nil
            focus(s)
            flash(phaseColor(s.phase))
        } else {
            lastDotTap = (s.id, Date())
        }
        pinnedID = s.id
        render()
    }

    @objc func focusCurrent() {
        guard trusted else { openAccessibilitySettings(); return }
        if let s = current { focus(s) } else { lastTerminal?.activate() }
    }

    @objc func openDetails() { view = .details; render() }
    @objc func openModels() { view = .models; render() }
    @objc func backToMain() { view = .main; render() }

    @objc func openHistory() {
        prompts = recentPrompts(session: current)
        scrubber.reloadData()
        view = .history
        render()
    }

    func openAccessibilitySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    // MARK: Verlauf (NSScrubber)

    func numberOfItems(for scrubber: NSScrubber) -> Int { max(prompts.count, 1) }

    func scrubber(_ scrubber: NSScrubber, viewForItemAt index: Int) -> NSScrubberItemView {
        let v = scrubber.makeItem(withIdentifier: .init("p"), owner: nil) as! NSScrubberTextItemView
        v.title = prompts.isEmpty ? L("Noch keine Prompts hier", "No prompts here yet") : String(prompts[index].replacingOccurrences(of: "\n", with: " ").prefix(80))
        return v
    }

    func scrubber(_ scrubber: NSScrubber, layout: NSScrubberFlowLayout, sizeForItemAt index: Int) -> NSSize {
        let t = prompts.isEmpty ? L("Noch keine Prompts hier", "No prompts here yet") : String(prompts[index].prefix(80))
        let w = (t as NSString).size(withAttributes: [.font: Look.text(13)]).width + 24
        return NSSize(width: min(max(w, 60), 280), height: 30)
    }

    func scrubber(_ scrubber: NSScrubber, didSelectItemAt index: Int) {
        guard prompts.indices.contains(index), let s = current else { return }
        let text = prompts[index].replacingOccurrences(of: "\n", with: " ")
        deliver([.text(text)], to: s) {}   // nur einfügen; „Senden“ schickt ab
    }

    // MARK: Menüleiste

    func setupMenuBar() {
        menuBarItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menuBarItem.button?.image = symbol("sparkle", "ClaudeTouch")
        let m = NSMenu()
        m.addItem(withTitle: L("Einstellungen…", "Settings…"), action: #selector(openSettings), keyEquivalent: ",").target = self
        m.addItem(.separator())
        m.addItem(withTitle: L("Volle Leiste zeigen", "Show full bar"), action: #selector(openFromStrip), keyEquivalent: "").target = self
        m.addItem(withTitle: L("Mini-Leiste zeigen", "Show mini bar"), action: #selector(hideBar), keyEquivalent: "").target = self
        m.addItem(.separator())
        m.addItem(withTitle: L("ClaudeTouch beenden", "Quit ClaudeTouch"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menuBarItem.menu = m
    }

    // MARK: Einstellungsfenster

    var settingsWindow: NSWindow?
    var settingsModel: SettingsModel?

    /// Nur zum Testen: Fenster als PNG nach ~/.claude/touchbar/settings.png
    func snapshotSettings() {
        guard let v = settingsWindow?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("settings.png"))
    }

    @objc func openSettings() {
        if settingsWindow == nil {
            let model = SettingsModel(projects: { [weak self] in
                guard let self else { return [] }
                var list = self.order.map(\.cwd).filter { !$0.isEmpty }
                if let c = self.current?.cwd, !c.isEmpty { list.insert(c, at: 0) }
                var seen = Set<String>()
                return list.filter { seen.insert($0).inserted }
            })
            settingsModel = model
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model)))
            w.title = "ClaudeTouch"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            settingsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.center()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}


// MARK: - Einstellungen (SwiftUI)

extension Notification.Name {
    static let ctCommandsChanged = Notification.Name("ct.commandsChanged")
    static let ctPrefsChanged = Notification.Name("ct.prefsChanged")
}

let symbolChoices = [
    "play.fill", "arrow.down.right.and.arrow.up.left", "square.and.pencil", "checkmark.seal", "hammer",
    "ant", "wrench.and.screwdriver", "magnifyingglass", "doc.text", "arrow.triangle.branch",
    "paperplane.fill", "arrow.clockwise", "text.bubble", "sparkles", "terminal", "bolt.fill",
]

let keyChoices: [(id: String, label: String)] = [
    ("esc", "Esc"), ("return", "Enter"), ("tab", "Tab"), ("shift-tab", L("⇧⇥ Modus", "⇧⇥ Mode")),
    ("up", "↑"), ("down", "↓"), ("left", "←"), ("right", "→"),
    ("ctrl-c", "⌃C"), ("ctrl-o", "⌃O"), ("ctrl-r", "⌃R"), ("ctrl-b", "⌃B"), ("ctrl-u", "⌃U"), ("backspace", "⌫"),
]

struct EditableCommand: Identifiable, Equatable {
    enum Kind: String { case text, key }
    var id = UUID()
    var title = ""
    var symbol = "play.fill"
    var kind = Kind.text
    var text = ""
    var enter = true
    var key = "esc"

    init() {}
    init(_ spec: ButtonSpec) {
        title = spec.title
        symbol = spec.symbol ?? ""
        if let k = spec.key, spec.text == nil {
            kind = .key; key = k
        } else {
            let t = spec.text ?? ""
            enter = t.hasSuffix("\n")
            text = enter ? String(t.dropLast()) : t
        }
    }

    var spec: ButtonSpec {
        kind == .key
            ? ButtonSpec(title: title, symbol: symbol.isEmpty ? nil : symbol, key: key)
            : ButtonSpec(title: title, symbol: symbol.isEmpty ? nil : symbol, text: text + (enter ? "\n" : ""))
    }
}

/// Liest und schreibt eine Befehlsdatei; jede Änderung wird sofort gespeichert und an die Leiste gemeldet.
final class CommandStore: ObservableObject {
    private(set) var url: URL?
    private var loading = false
    @Published var items: [EditableCommand] = [] { didSet { if !loading { save() } } }
    @Published var selection: EditableCommand.ID?

    init(url: URL?) { load(url) }

    func load(_ url: URL?) {
        self.url = url
        loading = true
        items = url.flatMap(loadSpecs)?.map(EditableCommand.init) ?? []
        loading = false
    }

    func save() {
        guard let url else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        let specs = items.filter { !$0.title.trimmingCharacters(in: .whitespaces).isEmpty }.map(\.spec)
        try? enc.encode(specs).write(to: url)
        NotificationCenter.default.post(name: .ctCommandsChanged, object: nil)
    }
}

// MARK: - Einrichtung (Skripte aus dem App-Bundle, Hooks in ~/.claude/settings.json)

enum Setup {
    static let settingsFile = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")
    static let events = ["UserPromptSubmit", "PreToolUse", "PostToolUse", "Notification", "Stop", "SessionStart", "SessionEnd"]
    static let hookCommand = "\"$HOME/.claude/touchbar/hook.sh\""
    static let statusCommand = "\"$HOME/.claude/touchbar/statusline.sh\""

    /// Kopiert hook.sh und statusline.sh aus dem Bundle nach ~/.claude/touchbar.
    static func installScripts() {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for name in ["hook.sh", "statusline.sh"] {
            guard let src = Bundle.main.url(forResource: name, withExtension: nil),
                  let data = try? Data(contentsOf: src) else { continue }
            let dst = dir.appendingPathComponent(name)
            if (try? Data(contentsOf: dst)) != data { try? data.write(to: dst) }
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dst.path)
        }
    }

    static var connected: Bool {
        guard let s = try? String(contentsOf: settingsFile, encoding: .utf8) else { return false }
        return s.contains("touchbar/hook.sh") && s.contains("touchbar/statusline.sh")
    }

    /// Trägt Hooks und Statuszeile ein, behält alles andere. Legt vorher eine Sicherung an.
    static func connect() -> Bool {
        let fm = FileManager.default
        var root: [String: Any] = [:]
        if let data = try? Data(contentsOf: settingsFile) {
            guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
            root = obj
            try? fm.removeItem(at: settingsFile.appendingPathExtension("bak-claudetouch"))
            try? fm.copyItem(at: settingsFile, to: settingsFile.appendingPathExtension("bak-claudetouch"))
        }
        var hooks = root["hooks"] as? [String: Any] ?? [:]
        for ev in events {
            var list = hooks[ev] as? [[String: Any]] ?? []
            let has = list.contains { (($0["hooks"] as? [[String: Any]]) ?? []).contains { ($0["command"] as? String)?.contains("touchbar/hook.sh") == true } }
            if !has { list.append(["hooks": [["type": "command", "command": hookCommand]]]) }
            hooks[ev] = list
        }
        root["hooks"] = hooks
        root["statusLine"] = ["type": "command", "command": statusCommand]
        guard let out = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return false }
        try? fm.createDirectory(at: settingsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? out.write(to: settingsFile)) != nil
    }
}

final class SettingsModel: ObservableObject {
    @Published var connected = Setup.connected
    @Published var connectFailed = false
    let global = CommandStore(url: buttonsFile)
    let project = CommandStore(url: nil)
    let projects: () -> [String]
    @Published var tab = 0
    @Published var login = SMAppService.mainApp.status == .enabled
    @Published var trusted = AXIsProcessTrusted()
    @Published var selectedProject = "" { didSet { project.load(selectedProject.isEmpty ? nil : projectFile(selectedProject)) } }

    init(projects: @escaping () -> [String]) {
        self.projects = projects
        selectedProject = projects().first ?? ""
    }

    func projectFile(_ cwd: String) -> URL { URL(fileURLWithPath: cwd).appendingPathComponent(".claude/touchbar.json") }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        TabView(selection: $model.tab) {
            GeneralTab(model: model)
                .tabItem { Label("Allgemein", systemImage: "gearshape") }.tag(0)
            CommandList(store: model.global,
                        hint: L("Erscheinen auf der Leiste, wenn Claude fertig ist. Gelten in allen Projekten.", "Appear on the bar when Claude is done. Apply to all projects."))
                .tabItem { Label("Befehle", systemImage: "square.grid.2x2") }.tag(1)
            ProjectTab(model: model)
                .tabItem { Label("Projekt", systemImage: "folder") }.tag(2)
        }
        .padding(20)
        .frame(width: 640, height: 460)
    }
}

struct GeneralTab: View {
    @AppStorage("onlyInTerminal") var onlyInTerminal = true
    @AppStorage("notifyDone") var notifyDone = true
    @AppStorage("soundDone") var soundDone = false
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section("Claude Code") {
                LabeledContent(L("Verbindung", "Connection")) {
                    if model.connected {
                        Label(L("Verbunden", "Connected"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Button(L("Mit Claude Code verbinden", "Connect to Claude Code")) {
                            model.connectFailed = !Setup.connect()
                            model.connected = Setup.connected
                        }
                    }
                }
                if !model.connected {
                    Text(model.connectFailed
                         ? L("~/.claude/settings.json ließ sich nicht lesen oder schreiben. Trag die Hooks von Hand ein (siehe README).", "Couldn't read or write ~/.claude/settings.json. Add the hooks by hand (see README).")
                         : L("Trägt Hooks und Statuszeile in ~/.claude/settings.json ein. Eine vorhandene Statuszeile wird ersetzt, eine Sicherung liegt daneben. Laufende Sitzungen neu starten.", "Adds hooks and the status line to ~/.claude/settings.json. An existing status line is replaced; a backup is saved next to it. Restart running sessions."))
                        .font(.callout).foregroundStyle(model.connectFailed ? .red : .secondary)
                }
            }
            Section("Touch Bar") {
                Toggle(L("Nur einblenden, wenn ein Terminal vorne ist", "Only show when a terminal is in front"), isOn: $onlyInTerminal)
                Text(L("Wisch über die Leiste, um sie auf die Mini-Leiste zu verkleinern. Ein Tipp auf den Claude-Knopf holt sie zurück.", "Swipe across the bar to shrink it to the mini bar. Tap the Claude button to bring it back."))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section(L("Wenn Claude fertig ist", "When Claude is done")) {
                Toggle(L("Mitteilung zeigen", "Show notification"), isOn: $notifyDone)
                Toggle(L("Ton abspielen", "Play sound"), isOn: $soundDone)
            }
            Section("System") {
                Toggle(L("Beim Login starten", "Open at login"), isOn: $model.login)
                    .onChange(of: model.login) { _, on in
                        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
                        catch { model.login = SMAppService.mainApp.status == .enabled }
                    }
                LabeledContent(L("Tasten senden", "Send keys")) {
                    if model.trusted {
                        Label(L("Erlaubt", "Allowed"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Button(L("In Bedienungshilfen erlauben…", "Allow in Accessibility…")) {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: onlyInTerminal) { _, _ in NotificationCenter.default.post(name: .ctPrefsChanged, object: nil) }
        .onAppear { model.trusted = AXIsProcessTrusted(); model.connected = Setup.connected }
    }
}

struct ProjectTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        let list = model.projects()
        VStack(alignment: .leading, spacing: 12) {
            if list.isEmpty {
                ContentUnavailableView(L("Kein Projekt aktiv", "No active project"), systemImage: "folder",
                    description: Text(L("Starte claude in einem Projektordner. Dann kannst du hier Befehle nur für dieses Projekt anlegen.", "Start claude in a project folder. Then you can add commands for that project only.")))
            } else {
                Picker(L("Projekt", "Project"), selection: $model.selectedProject) {
                    ForEach(list, id: \.self) { Text(($0 as NSString).lastPathComponent).tag($0) }
                }
                .frame(maxWidth: 320)
                CommandList(store: model.project,
                            hint: "Erscheinen vor deinen globalen Befehlen, nur in diesem Projekt. Gespeichert in .claude/touchbar.json.")
            }
        }
    }
}

struct CommandList: View {
    @ObservedObject var store: CommandStore
    let hint: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if store.items.isEmpty {
                ContentUnavailableView {
                    Label(L("Noch keine Befehle", "No commands yet"), systemImage: "square.grid.2x2")
                } description: {
                    Text(hint)
                } actions: {
                    Button(L("Befehl hinzufügen", "Add command")) { add() }
                }
            } else {
                List(selection: $store.selection) {
                    ForEach($store.items) { $item in CommandRow(item: $item) }
                        .onMove { store.items.move(fromOffsets: $0, toOffset: $1) }
                }
                .listStyle(.bordered(alternatesRowBackgrounds: true))
                HStack(spacing: 4) {
                    Button { add() } label: { Image(systemName: "plus") }
                        .help(L("Befehl hinzufügen", "Add command"))
                    Button { remove() } label: { Image(systemName: "minus") }
                        .disabled(store.selection == nil)
                        .help(L("Ausgewählten Befehl löschen", "Delete selected command"))
                    Text(hint + L(" Ziehen zum Sortieren.", " Drag to reorder."))
                        .font(.callout).foregroundStyle(.secondary)
                        .padding(.leading, 8)
                }
                .buttonStyle(.bordered)
            }
        }
    }

    func add() {
        var c = EditableCommand()
        c.title = L("Neu", "New")
        store.items.append(c)
        store.selection = c.id
    }

    func remove() {
        store.items.removeAll { $0.id == store.selection }
        store.selection = nil
    }
}

struct CommandRow: View {
    @Binding var item: EditableCommand

    var body: some View {
        HStack(spacing: 10) {
            Menu {
                ForEach(symbolChoices, id: \.self) { name in
                    Button { item.symbol = name } label: { Label(name, systemImage: name) }
                }
                Divider()
                Button(L("Ohne Symbol", "No symbol")) { item.symbol = "" }
            } label: {
                Image(systemName: item.symbol.isEmpty ? "circle.dashed" : item.symbol)
                    .frame(width: 18)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L("Symbol wählen", "Choose symbol"))

            TextField("Name", text: $item.title)
                .textFieldStyle(.roundedBorder)
                .frame(width: 110)

            Picker("", selection: $item.kind) {
                Text("Text").tag(EditableCommand.Kind.text)
                Text(L("Taste", "Key")).tag(EditableCommand.Kind.key)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 110)

            if item.kind == .text {
                TextField(L("Was getippt wird, z. B. /compact", "What gets typed, e.g. /compact"), text: $item.text)
                    .textFieldStyle(.roundedBorder)
                Toggle("Enter", isOn: $item.enter)
                    .toggleStyle(.checkbox)
                    .help(L("Nach dem Tippen Enter drücken (abschicken)", "Press Enter after typing (send)"))
            } else {
                Picker("", selection: $item.key) {
                    ForEach(keyChoices, id: \.id) { Text($0.label).tag($0.id) }
                }
                .labelsHidden()
                .frame(width: 140)
                Spacer()
            }
        }
        .padding(.vertical, 2)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
