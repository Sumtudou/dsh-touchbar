// DSH Touch Bar — a system-modal Touch Bar HUD for DeepSeek Harness.
//
// Reads ~/.dsh/state/session-hud.json, written by the dsh-session-hud Host
// plugin, and shows the active Session's title, status, token counts, total
// spend, previous step's spend, and the account balance. Tapping the strip
// opens the Web UI.
//
// The system-modal Touch Bar API is private (present in AppKit at runtime but
// absent from the public SDK), so it is called through the Objective-C runtime.
//
// A dock-less app needs somewhere to live, so it also puts a menu bar item in
// place: strip status, re-present, open the Web UI, launch at login, quit.
//
// `--snapshot <path>` renders the same view offscreen to a PNG for layout
// review without the hardware Touch Bar; `--doctor` prints an environment
// report for bug reports.

import Cocoa
import Network
import ObjectiveC.runtime

// MARK: - Build metadata

enum BuildInfo {
    /// Short version from the bundle, or `dev` when running a bare binary.
    static let version: String = {
        guard let value = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
              value.isEmpty == false else { return "dev" }
        return value
    }()
}

// MARK: - Localization

/// Two languages, chosen from the system preference the first time the process
/// reads it. `DSH_TOUCHBAR_LANG=zh|en` forces one for screenshots and tests.
enum L10n {
    static let isChinese: Bool = {
        if let override = ProcessInfo.processInfo.environment["DSH_TOUCHBAR_LANG"]?.lowercased(),
           override.isEmpty == false {
            return override.hasPrefix("zh")
        }
        return (Locale.preferredLanguages.first ?? "en").lowercased().hasPrefix("zh")
    }()

    static func t(_ chinese: String, _ english: String) -> String {
        isChinese ? chinese : english
    }
}

// MARK: - Private API bridge

/// Calls `+[NSTouchBar presentSystemModalTouchBar:systemTrayItemIdentifier:]`.
@discardableResult
func presentSystemModal(_ bar: NSTouchBar, tray: NSTouchBarItem.Identifier) -> Bool {
    let selector = NSSelectorFromString("presentSystemModalTouchBar:systemTrayItemIdentifier:")
    guard let cls = NSClassFromString("NSTouchBar"),
          let metaClass = object_getClass(cls),
          let implementation = class_getMethodImplementation(metaClass, selector) else {
        return false
    }
    typealias Fn = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void
    let call = unsafeBitCast(implementation, to: Fn.self)
    let trayValue = tray.rawValue as NSString
    call(cls as AnyObject, selector,
         Unmanaged.passUnretained(bar).toOpaque(),
         Unmanaged.passUnretained(trayValue).toOpaque())
    return true
}

// MARK: - Feed model

struct Tokens {
    let input: Int
    let output: Int
    let cacheRead: Int
    let cacheWrite: Int
}

struct LastStep {
    let cost: Double
    let time: Double
}

struct Balance {
    let currency: String
    let total: Double
    let available: Bool
}

struct SessionFeed {
    let title: String?
    let running: Bool
    let waiting: Bool
    let model: String
    let rate: String
    let tokens: Tokens
    let cost: Double?
    let last: LastStep?
}

struct Feed {
    let stamp: Double
    let session: SessionFeed?
    let balance: Balance?
}

enum FeedReader {
    static var fileURL: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".dsh/state/session-hud.json")
    }

    static func read() -> Feed? {
        guard let data = try? Data(contentsOf: fileURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let stamp = root["ts"] as? Double else {
            return nil
        }
        let balance = (root["balance"] as? [String: Any]).map {
            Balance(
                currency: $0["currency"] as? String ?? "CNY",
                total: $0["total"] as? Double ?? 0,
                available: $0["available"] as? Bool ?? true
            )
        }
        guard let raw = root["session"] as? [String: Any] else {
            return Feed(stamp: stamp, session: nil, balance: balance)
        }
        let tokens = raw["tokens"] as? [String: Any] ?? [:]
        let lastRaw = raw["last"] as? [String: Any]
        return Feed(
            stamp: stamp,
            session: SessionFeed(
                title: raw["title"] as? String,
                running: raw["running"] as? Bool ?? false,
                waiting: raw["waiting"] as? Bool ?? false,
                model: raw["model"] as? String ?? "",
                rate: raw["rate"] as? String ?? "",
                tokens: Tokens(
                    input: tokens["input"] as? Int ?? 0,
                    output: tokens["output"] as? Int ?? 0,
                    cacheRead: tokens["cacheRead"] as? Int ?? 0,
                    cacheWrite: tokens["cacheWrite"] as? Int ?? 0
                ),
                cost: raw["cost"] as? Double,
                last: lastRaw.map { LastStep(cost: $0["cost"] as? Double ?? 0, time: $0["time"] as? Double ?? 0) }
            ),
            balance: balance
        )
    }
}

// MARK: - Beacon listener

/// Loopback HTTP endpoint the Web UI reports the visible Session to:
/// `GET /session?id=<sessionId>`. The App relays it to the Host plugin through
/// `~/.dsh/state/touchbar-view.json`, because only the browser knows which
/// Session the user is looking at.
final class BeaconServer {
    static let shared = BeaconServer()
    static let port: UInt16 = 17866

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "dev.jay.dsh-touchbar.beacon")

    func start() {
        guard listener == nil, let port = NWEndpoint.Port(rawValue: Self.port) else { return }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        do {
            let listener = try NWListener(using: parameters, on: port)
            listener.newConnectionHandler = { [weak self] connection in
                self?.handle(connection)
            }
            listener.stateUpdateHandler = { state in
                if case let .failed(error) = state { NSLog("dsh-touchbar: beacon failed: \(error)") }
            }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            NSLog("dsh-touchbar: cannot listen on \(Self.port): \(error)")
        }
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            guard let self, let data, let text = String(data: data, encoding: .utf8) else {
                connection.cancel()
                return
            }
            let head = text.split(separator: "\r\n", maxSplits: 1, omittingEmptySubsequences: false)
                .first.map(String.init) ?? text
            let parts = head.split(separator: " ")
            let method = parts.first.map(String.init) ?? "GET"
            let target = parts.count > 1 ? String(parts[1]) : "/"
            if method == "OPTIONS" {
                self.reply(connection, status: "204 No Content")
                return
            }
            guard method == "GET" || method == "HEAD" else {
                self.reply(connection, status: "405 Method Not Allowed")
                return
            }
            guard let components = URLComponents(string: "http://127.0.0.1\(target)"),
                  components.path == "/session",
                  let id = components.queryItems?.first(where: { $0.name == "id" })?.value,
                  Self.isPlausibleSessionID(id) else {
                self.reply(connection, status: "404 Not Found")
                return
            }
            self.record(id)
            self.reply(connection, status: "204 No Content")
        }
    }

    /// Anything on the machine can post a beacon; keep the value bounded and
    /// boring so it can never be more than an opaque Session id in the feed.
    private static func isPlausibleSessionID(_ id: String) -> Bool {
        guard id.isEmpty == false, id.count <= 128 else { return false }
        return id.allSatisfy { character in
            character.isLetter || character.isNumber
                || character == "-" || character == "_" || character == "." || character == ":"
        }
    }

    private func reply(_ connection: NWConnection, status: String) {
        var response = "HTTP/1.1 \(status)\r\n"
        response += "Access-Control-Allow-Origin: *\r\n"
        response += "Access-Control-Allow-Private-Network: true\r\n"
        response += "Access-Control-Allow-Methods: GET, POST, OPTIONS\r\n"
        response += "Access-Control-Allow-Headers: *\r\n"
        response += "Content-Length: 0\r\n"
        response += "Connection: close\r\n\r\n"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func record(_ id: String) {
        let file = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".dsh/state/touchbar-view.json")
        let payload: [String: Any] = ["id": id, "ts": Date().timeIntervalSince1970 * 1000]
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}

// MARK: - Configuration

enum AppConfig {
    /// Where a tap sends the user. `DSH_WEB_URL` wins, then
    /// `~/.dsh/state/touchbar.json` (`{ "webUrl": "..." }`), then loopback.
    static var webURL: URL {
        if let raw = ProcessInfo.processInfo.environment["DSH_WEB_URL"], let url = URL(string: raw) {
            return url
        }
        let file = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".dsh/state/touchbar.json")
        if let data = try? Data(contentsOf: file),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let raw = object["webUrl"] as? String,
           let url = URL(string: raw) {
            return url
        }
        return URL(string: "http://127.0.0.1:8123/")!
    }
}

// MARK: - Launch at login

/// A per-user LaunchAgent, rather than `SMAppService`: this app is ad-hoc
/// signed and may live anywhere (including a build directory), and a login
/// agent only needs an absolute path to the executable.
enum LaunchAtLogin {
    static let label = "dev.jay.dsh-touchbar"

    static var agentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(label).plist")
    }

    static var isEnabled: Bool {
        FileManager.default.fileExists(atPath: agentURL.path)
    }

    /// Enable or disable the agent. Returns false when the plist could not be
    /// written (a read-only home, typically).
    @discardableResult
    static func set(_ enabled: Bool) -> Bool {
        enabled ? enable() : disable()
    }

    private static func enable() -> Bool {
        let bundle = Bundle.main.bundleURL
        guard bundle.pathExtension == "app" else { return false }
        // `open -a` goes through LaunchServices, so the agent starts a real
        // foreground app rather than a bare executable in the login session.
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": ["/usr/bin/open", "-a", bundle.path],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua",
            "ProcessType": "Interactive",
        ]
        guard let data = try? PropertyListSerialization.data(
            fromPropertyList: plist, format: .xml, options: 0
        ) else { return false }
        do {
            try FileManager.default.createDirectory(
                at: agentURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try data.write(to: agentURL, options: .atomic)
        } catch {
            NSLog("dsh-touchbar: cannot write login agent: \(error)")
            return false
        }
        // Re-bootstrap so an edited path takes effect; a failure here only
        // means the agent was not loaded yet, which RunAtLoad covers next login.
        launchctl(["bootout", domain, agentURL.path])
        launchctl(["bootstrap", domain, agentURL.path])
        return true
    }

    private static func disable() -> Bool {
        launchctl(["bootout", domain, agentURL.path])
        do {
            try FileManager.default.removeItem(at: agentURL)
        } catch {
            // Already absent is the state we want.
        }
        return true
    }

    private static var domain: String { "gui/\(getuid())" }

    @discardableResult
    private static func launchctl(_ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return -1
        }
        process.waitUntilExit()
        return process.terminationStatus
    }
}

// MARK: - Formatting

func trimZero(_ text: String) -> String {
    text.hasSuffix(".0") ? String(text.dropLast(2)) : text
}

func compactTokens(_ value: Int) -> String {
    let magnitude = abs(value)
    if magnitude >= 1_000_000 { return trimZero(String(format: "%.1f", Double(value) / 1_000_000)) + "M" }
    if magnitude >= 10_000 { return trimZero(String(format: "%.0f", Double(value) / 1_000)) + "k" }
    if magnitude >= 1_000 { return trimZero(String(format: "%.1f", Double(value) / 1_000)) + "k" }
    return String(value)
}

func money(_ value: Double, symbol: String = "¥") -> String {
    if value <= 0 { return symbol + "0" }
    if value >= 1 { return symbol + String(format: "%.2f", value) }
    if value >= 0.01 { return symbol + String(format: "%.3f", value) }
    if value >= 0.0001 { return symbol + String(format: "%.4f", value) }
    return symbol + String(format: "%.6f", value)
}

// MARK: - Strip view

final class HUDView: NSView {
    let dot = NSView()
    let titleLabel = NSTextField(labelWithString: "DSH")
    let statusLabel = NSTextField(labelWithString: "")
    let tokenLabel = NSTextField(labelWithString: "")
    let costLabel = NSTextField(labelWithString: "")
    let lastLabel = NSTextField(labelWithString: "")
    let balanceLabel = NSTextField(labelWithString: "")
    private let stack = NSStackView()
    private let spacer = NSView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = true
        if frameRect == .zero { frame = NSRect(x: 0, y: 0, width: 860, height: 30) }

        configure(titleLabel, size: 15, weight: .medium, color: .white)
        configure(statusLabel, size: 13, weight: .regular, color: NSColor(white: 0.62, alpha: 1))
        configure(tokenLabel, size: 12, weight: .regular, color: NSColor(white: 0.55, alpha: 1))
        configure(costLabel, size: 15, weight: .semibold, color: .white)
        configure(lastLabel, size: 12, weight: .regular, color: NSColor(white: 0.55, alpha: 1))
        configure(balanceLabel, size: 12, weight: .regular, color: NSColor(white: 0.72, alpha: 1))

        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        for label in [statusLabel, tokenLabel, costLabel, lastLabel, balanceLabel] {
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
            label.setContentHuggingPriority(.required, for: .horizontal)
        }
        tokenLabel.alignment = .right
        costLabel.alignment = .right
        lastLabel.alignment = .right
        balanceLabel.alignment = .right

        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        dot.layer?.backgroundColor = NSColor.systemGreen.cgColor
        dot.translatesAutoresizingMaskIntoConstraints = false

        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        for view in [dot, titleLabel, statusLabel, spacer, tokenLabel, costLabel, lastLabel, balanceLabel] as [NSView] {
            stack.addArrangedSubview(view)
        }
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8),
            spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 12),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func configure(_ label: NSTextField, size: CGFloat, weight: NSFont.Weight, color: NSColor) {
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = color
        label.backgroundColor = .clear
        label.isBordered = false
        label.isEditable = false
        label.isSelectable = false
        label.maximumNumberOfLines = 1
        label.cell?.truncatesLastVisibleLine = true
    }

    private func balanceText(_ balance: Balance?) -> String {
        guard let balance else { return "" }
        let symbol = balance.currency == "CNY" ? "¥" : "$"
        return L10n.t("余额 ", "Balance ") + money(balance.total, symbol: symbol)
    }

    func render(_ feed: Feed?) {
        guard let feed else {
            titleLabel.stringValue = "DSH"
            statusLabel.stringValue = L10n.t("等待状态文件", "Waiting for status")
            statusLabel.textColor = NSColor(white: 0.55, alpha: 1)
            tokenLabel.stringValue = ""
            costLabel.stringValue = ""
            lastLabel.stringValue = ""
            balanceLabel.stringValue = ""
            costLabel.isHidden = false
            dot.layer?.backgroundColor = NSColor(white: 0.4, alpha: 1).cgColor
            return
        }
        balanceLabel.stringValue = balanceText(feed.balance)
        let stale = Date().timeIntervalSince1970 * 1000 - feed.stamp > 12_000
        guard let session = feed.session else {
            titleLabel.stringValue = L10n.t("无活跃会话", "No active session")
            statusLabel.stringValue = stale ? L10n.t("离线", "Offline") : L10n.t("待命", "Idle")
            statusLabel.textColor = NSColor(white: 0.55, alpha: 1)
            tokenLabel.stringValue = ""
            costLabel.stringValue = ""
            costLabel.isHidden = false
            lastLabel.stringValue = ""
            dot.layer?.backgroundColor = NSColor(white: 0.4, alpha: 1).cgColor
            return
        }

        titleLabel.stringValue = session.title ?? L10n.t("未命名会话", "Untitled session")
        if session.waiting {
            statusLabel.stringValue = L10n.t("等你审批", "Approval needed")
            statusLabel.textColor = NSColor.systemOrange
            dot.layer?.backgroundColor = NSColor.systemOrange.cgColor
        } else if session.running {
            statusLabel.stringValue = L10n.t("思考中", "Thinking")
            statusLabel.textColor = NSColor(white: 0.72, alpha: 1)
            dot.layer?.backgroundColor = NSColor.systemBlue.cgColor
        } else {
            statusLabel.stringValue = stale ? L10n.t("离线", "Offline") : L10n.t("待命", "Idle")
            statusLabel.textColor = NSColor(white: 0.55, alpha: 1)
            dot.layer?.backgroundColor = NSColor.systemGreen.cgColor
        }

        let billed = session.tokens.input + session.tokens.cacheRead + session.tokens.cacheWrite
        tokenLabel.stringValue = "↑\(compactTokens(billed)) ↓\(compactTokens(session.tokens.output))"
        costLabel.stringValue = session.cost.map { money($0) } ?? "—"
        costLabel.isHidden = session.cost == nil
        lastLabel.stringValue = session.last.map { L10n.t("上步 ", "prev ") + money($0.cost) } ?? ""
    }
}

// MARK: - Offscreen snapshot

/// Synthetic feed used for the repository screenshot; contains no personal data.
func demoFeed() -> Feed {
    Feed(
        stamp: Date().timeIntervalSince1970 * 1000,
        session: SessionFeed(
            title: "Refactor the payment service",
            running: true,
            waiting: false,
            model: "deepseek-flash",
            rate: "peak",
            tokens: Tokens(input: 41_200, output: 118_400, cacheRead: 9_800_000, cacheWrite: 0),
            cost: 1.83,
            last: LastStep(cost: 0.0092, time: 0)
        ),
        balance: Balance(currency: "CNY", total: 120.00, available: true)
    )
}

/// Render one feed offscreen to a PNG so the layout can be inspected without
/// looking at the hardware Touch Bar.
func render(_ feed: Feed?, to path: String) -> Int32 {
    let size = NSSize(width: 860, height: 30)
    let container = NSView(frame: NSRect(origin: .zero, size: size))
    container.wantsLayer = true
    container.layer?.backgroundColor = NSColor.black.cgColor
    let view = HUDView(frame: NSRect(origin: .zero, size: size))
    view.render(feed)
    container.addSubview(view)
    let window = NSWindow(contentRect: container.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = container
    container.layoutSubtreeIfNeeded()
    guard let rep = container.bitmapImageRepForCachingDisplay(in: container.bounds) else { return 1 }
    container.cacheDisplay(in: container.bounds, to: rep)
    guard let data = rep.representation(using: .png, properties: [:]) else { return 1 }
    do {
        try data.write(to: URL(fileURLWithPath: path))
        return 0
    } catch {
        return 1
    }
}

func snapshot(to path: String, demo: Bool = false) -> Int32 {
    render(demo ? demoFeed() : FeedReader.read(), to: path)
}

/// A scripted feed for the README animation: the strip follows one Session,
/// the user switches tabs, an approval lands, and the Session goes idle.
/// Synthetic by design — a real Session's title is nobody else's business.
func demoTimeline(at time: Double) -> Feed {
    let switchAt = 4.6
    let approvalAt = 7.2
    let approvalDone = 9.0
    let idleAt = 10.6

    func ramp(_ from: Double, _ to: Double) -> Double {
        guard to > from else { return 1 }
        return min(max((time - from) / (to - from), 0), 1)
    }

    let session: SessionFeed
    if time < switchAt {
        let progress = ramp(0, switchAt)
        session = SessionFeed(
            title: "Refactor the payment service",
            running: true,
            waiting: false,
            model: "deepseek-flash",
            rate: "peak",
            tokens: Tokens(
                input: 41_200 + Int(3_600 * progress),
                output: 118_400 + Int(2_100 * progress),
                cacheRead: 9_800_000 + Int(120_000 * progress),
                cacheWrite: 0
            ),
            cost: 1.80 + 0.06 * progress,
            last: LastStep(cost: 0.0092, time: 0)
        )
    } else {
        let waiting = time >= approvalAt && time < approvalDone
        let running = !waiting && time < idleAt
        let progress = ramp(switchAt, idleAt)
        session = SessionFeed(
            title: "Review the release checklist",
            running: running || waiting,
            waiting: waiting,
            model: "deepseek-flash",
            rate: "peak",
            tokens: Tokens(
                input: 12_400 + Int(5_200 * progress),
                output: 31_200 + Int(4_800 * progress),
                cacheRead: 1_200_000 + Int(260_000 * progress),
                cacheWrite: 0
            ),
            cost: 0.09 + 0.03 * progress,
            last: LastStep(cost: 0.0041, time: 0)
        )
    }

    return Feed(
        stamp: Date().timeIntervalSince1970 * 1000,
        session: session,
        balance: Balance(currency: "CNY", total: 120.00, available: true)
    )
}

/// Write the demo animation as numbered PNG frames; scripts/make-demo.sh turns
/// them into docs/demo.gif.
func recordDemo(to directory: String, fps: Double = 8, seconds: Double = 12) -> Int32 {
    do {
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    } catch {
        return 1
    }
    let count = Int(seconds * fps)
    for index in 0..<count {
        let frame = (directory as NSString).appendingPathComponent(String(format: "frame-%03d.png", index))
        let feed = demoTimeline(at: Double(index) / fps)
        if render(feed, to: frame) != 0 { return 1 }
    }
    return 0
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSTouchBarDelegate, NSMenuDelegate {
    private let mainItem = NSTouchBarItem.Identifier("dev.jay.dsh.hud.strip")
    private let trayItem = NSTouchBarItem.Identifier("dev.jay.dsh.hud.tray")
    private var bar: NSTouchBar?
    private var hud: HUDView?
    private var statusItem: NSStatusItem?
    private var timer: Timer?
    private var presented = false
    private var lastStamp: Double?
    private var lastRenderAt = Date.distantPast
    private var lastPresentAttempt = Date.distantPast

    func applicationDidFinishLaunching(_ notification: Notification) {
        installStatusItem()

        let touchBar = NSTouchBar()
        touchBar.delegate = self
        touchBar.defaultItemIdentifiers = [mainItem]
        bar = touchBar
        presented = presentSystemModal(touchBar, tray: trayItem)
        BeaconServer.shared.start()

        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self else { return }
            let now = Date()
            // A failed present (no Touch Bar, or the API vanished) is retried
            // slowly: the old 2 Hz retry bought nothing and woke the CPU.
            if !self.presented, let bar = self.bar,
               now.timeIntervalSince(self.lastPresentAttempt) > 5 {
                self.lastPresentAttempt = now
                self.presented = presentSystemModal(bar, tray: self.trayItem)
            }
            // The feed carries a timestamp; while it stays put, an idle app only
            // needs a re-render every few seconds to age "离线" correctly.
            let feed = FeedReader.read()
            let stamp = feed?.stamp ?? -1
            if stamp != self.lastStamp || now.timeIntervalSince(self.lastRenderAt) > 5 {
                self.lastStamp = stamp
                self.lastRenderAt = now
                self.hud?.render(feed)
            }
        }
        timer?.fire()
    }

    // MARK: Menu bar

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = Self.menuBarIcon()
        item.button?.toolTip = "DSH Touch Bar \(BuildInfo.version)"
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    /// A template image of the strip itself: the menu bar is the only sign the
    /// app is alive for people without a Touch Bar.
    private static func menuBarIcon() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.setStroke()
            NSColor.black.setFill()
            let outline = NSBezierPath(
                roundedRect: NSRect(x: 1.25, y: 5.25, width: 15.5, height: 7.5),
                xRadius: 3.75, yRadius: 3.75
            )
            outline.lineWidth = 1.4
            outline.stroke()
            NSBezierPath(ovalIn: NSRect(x: 4.0, y: 7.4, width: 3.2, height: 3.2)).fill()
            NSBezierPath(
                roundedRect: NSRect(x: 9.0, y: 8.1, width: 5.4, height: 1.8),
                xRadius: 0.9, yRadius: 0.9
            ).fill()
            return true
        }
        image.isTemplate = true
        return image
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let header = NSMenuItem(title: "DSH Touch Bar \(BuildInfo.version)", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        let state = NSMenuItem(
            title: presented
                ? L10n.t("状态：已挂到 Touch Bar", "Status: on the Touch Bar")
                : L10n.t("状态：未挂上（这台 Mac 有 Touch Bar 吗？）", "Status: not attached (any Touch Bar here?)"),
            action: nil, keyEquivalent: ""
        )
        state.isEnabled = false
        menu.addItem(state)
        menu.addItem(.separator())

        menu.addItem(menuItem(L10n.t("打开 DSH 网页", "Open DSH Web UI"), #selector(openWebUI), "o"))
        menu.addItem(menuItem(L10n.t("重新挂到 Touch Bar", "Re-attach Touch Bar"), #selector(showBar), "r"))
        menu.addItem(.separator())

        let login = menuItem(L10n.t("开机自启", "Launch at login"), #selector(toggleLaunchAtLogin))
        login.state = LaunchAtLogin.isEnabled ? .on : .off
        menu.addItem(login)
        menu.addItem(menuItem(L10n.t("打开状态文件目录", "Reveal status folder"), #selector(revealStateDirectory)))
        menu.addItem(.separator())
        menu.addItem(menuItem(L10n.t("退出 DSH Touch Bar", "Quit DSH Touch Bar"), #selector(quit), "q"))
    }

    private func menuItem(_ title: String, _ action: Selector, _ key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func toggleLaunchAtLogin() {
        LaunchAtLogin.set(!LaunchAtLogin.isEnabled)
    }

    @objc private func revealStateDirectory() {
        let state = FeedReader.fileURL.deletingLastPathComponent()
        let manager = FileManager.default
        if manager.fileExists(atPath: state.path) {
            NSWorkspace.shared.open(state)
        } else if manager.fileExists(atPath: state.deletingLastPathComponent().path) {
            NSWorkspace.shared.open(state.deletingLastPathComponent())
        } else {
            NSWorkspace.shared.open(manager.homeDirectoryForCurrentUser)
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    // MARK: Touch Bar

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        if identifier == mainItem {
            let item = NSCustomTouchBarItem(identifier: identifier)
            let view = HUDView(frame: NSRect(x: 0, y: 0, width: 860, height: 30))
            view.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(openWebUI)))
            hud = view
            item.view = view
            return item
        }
        let item = NSCustomTouchBarItem(identifier: identifier)
        let button = NSButton(title: "DSH", target: self, action: #selector(showBar))
        button.bezelStyle = .rounded
        item.view = button
        return item
    }

    @objc func showBar() {
        guard let bar else { return }
        lastPresentAttempt = Date()
        presented = presentSystemModal(bar, tray: trayItem)
    }

    @objc func openWebUI() {
        NSWorkspace.shared.open(AppConfig.webURL)
    }
}

// MARK: - Doctor

func runtimeArchitecture() -> String {
    #if arch(arm64)
    return "arm64"
    #elseif arch(x86_64)
    return "x86_64"
    #else
    return "unknown"
    #endif
}

func systemModalTouchBarAvailable() -> Bool {
    guard let cls = NSClassFromString("NSTouchBar"), let meta = object_getClass(cls) else { return false }
    let selector = NSSelectorFromString("presentSystemModalTouchBar:systemTrayItemIdentifier:")
    return class_getMethodImplementation(meta, selector) != nil
}

/// Environment report for bug reports; `dsh-touchbar --doctor`.
func doctor() -> Int32 {
    var issues = 0
    func report(_ ok: Bool, _ title: String, _ detail: String = "") {
        if !ok { issues += 1 }
        print("\(ok ? "✓" : "✗") \(title)\(detail.isEmpty ? "" : " — \(detail)")")
    }

    print("DSH Touch Bar \(BuildInfo.version) · \(ProcessInfo.processInfo.operatingSystemVersionString) · \(runtimeArchitecture())")
    report(Bundle.main.bundleURL.pathExtension == "app", "app bundle", Bundle.main.bundlePath)
    report(systemModalTouchBarAvailable(), "system-modal Touch Bar API")

    let feedURL = FeedReader.fileURL
    let attributes = try? FileManager.default.attributesOfItem(atPath: feedURL.path)
    let modified = attributes?[.modificationDate] as? Date
    let age = modified.map { Date().timeIntervalSince($0) } ?? .infinity
    report(age < 15, "status feed", feedURL.path + (modified == nil ? " (missing — is the DSH plugin installed?)" : String(format: " (%.0fs old)", age)))

    if let feed = FeedReader.read() {
        report(true, "feed content", feed.session?.title ?? "no active session")
    } else if modified != nil {
        report(false, "feed content", "unreadable JSON")
    }

    let lsof = Process()
    lsof.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
    lsof.arguments = ["-nP", "-iTCP:\(BeaconServer.port)", "-sTCP:LISTEN"]
    let pipe = Pipe()
    lsof.standardOutput = pipe
    lsof.standardError = FileHandle.nullDevice
    if (try? lsof.run()) != nil {
        lsof.waitUntilExit()
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        report(!output.isEmpty, "beacon port \(BeaconServer.port)", output.isEmpty ? "nobody listening — the app is not running" : "listening")
    }

    report(LaunchAtLogin.isEnabled, "launch at login", LaunchAtLogin.agentURL.path)
    print("  web URL: \(AppConfig.webURL.absoluteString)")
    print(issues == 0 ? "no problems found" : "\(issues) problem(s) above")
    return 0
}

// MARK: - Entry point

let usage = """
DSH Touch Bar \(BuildInfo.version) — a Touch Bar HUD for DeepSeek Harness.

Usage:
  dsh-touchbar                          run the app
  dsh-touchbar --doctor                 print an environment report
  dsh-touchbar --snapshot <path> [--demo]
                                        render the strip to a PNG
  dsh-touchbar --record <dir>           write demo frames for docs/demo.gif
  dsh-touchbar --set-launch-at-login on|off
  dsh-touchbar --version | --help

See https://github.com/Sumtudou/dsh-touchbar
"""

_ = NSApplication.shared

let arguments = CommandLine.arguments
if arguments.contains("--version") {
    print("DSH Touch Bar \(BuildInfo.version)")
    exit(0)
}
if arguments.contains("--help") || arguments.contains("-h") {
    print(usage)
    exit(0)
}
if arguments.contains("--doctor") {
    exit(doctor())
}
if let index = arguments.firstIndex(of: "--snapshot"), index + 1 < arguments.count {
    exit(snapshot(to: arguments[index + 1], demo: arguments.contains("--demo")))
}
if let index = arguments.firstIndex(of: "--record"), index + 1 < arguments.count {
    exit(recordDemo(to: arguments[index + 1]))
}
if let index = arguments.firstIndex(of: "--set-launch-at-login"), index + 1 < arguments.count {
    exit(LaunchAtLogin.set(arguments[index + 1] == "on") ? 0 : 1)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
