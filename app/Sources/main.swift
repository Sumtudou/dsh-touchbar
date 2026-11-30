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
// `--snapshot <path>` renders the same view offscreen to a PNG for layout
// review without the hardware Touch Bar.

import Cocoa
import Network
import ObjectiveC.runtime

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
            guard let components = URLComponents(string: "http://127.0.0.1\(target)"),
                  components.path == "/session",
                  let id = components.queryItems?.first(where: { $0.name == "id" })?.value,
                  id.isEmpty == false else {
                self.reply(connection, status: "404 Not Found")
                return
            }
            self.record(id)
            self.reply(connection, status: "204 No Content")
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
        return "余额 " + money(balance.total, symbol: symbol)
    }

    func render(_ feed: Feed?) {
        guard let feed else {
            titleLabel.stringValue = "DSH"
            statusLabel.stringValue = "等待状态文件"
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
            titleLabel.stringValue = "无活跃会话"
            statusLabel.stringValue = stale ? "离线" : "待命"
            statusLabel.textColor = NSColor(white: 0.55, alpha: 1)
            tokenLabel.stringValue = ""
            costLabel.stringValue = ""
            costLabel.isHidden = false
            lastLabel.stringValue = ""
            dot.layer?.backgroundColor = NSColor(white: 0.4, alpha: 1).cgColor
            return
        }

        titleLabel.stringValue = session.title ?? "未命名会话"
        if session.waiting {
            statusLabel.stringValue = "等你审批"
            statusLabel.textColor = NSColor.systemOrange
            dot.layer?.backgroundColor = NSColor.systemOrange.cgColor
        } else if session.running {
            statusLabel.stringValue = "思考中"
            statusLabel.textColor = NSColor(white: 0.72, alpha: 1)
            dot.layer?.backgroundColor = NSColor.systemBlue.cgColor
        } else {
            statusLabel.stringValue = stale ? "离线" : "待命"
            statusLabel.textColor = NSColor(white: 0.55, alpha: 1)
            dot.layer?.backgroundColor = NSColor.systemGreen.cgColor
        }

        let billed = session.tokens.input + session.tokens.cacheRead + session.tokens.cacheWrite
        tokenLabel.stringValue = "↑\(compactTokens(billed)) ↓\(compactTokens(session.tokens.output))"
        costLabel.stringValue = session.cost.map { money($0) } ?? "—"
        costLabel.isHidden = session.cost == nil
        lastLabel.stringValue = session.last.map { "上步 " + money($0.cost) } ?? ""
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

/// Render the HUD offscreen to a PNG so the layout can be inspected without
/// looking at the hardware Touch Bar.
func snapshot(to path: String, demo: Bool = false) -> Int32 {
    let size = NSSize(width: 860, height: 30)
    let container = NSView(frame: NSRect(origin: .zero, size: size))
    container.wantsLayer = true
    container.layer?.backgroundColor = NSColor.black.cgColor
    let view = HUDView(frame: NSRect(origin: .zero, size: size))
    view.render(demo ? demoFeed() : FeedReader.read())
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

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSTouchBarDelegate {
    private let mainItem = NSTouchBarItem.Identifier("dev.jay.dsh.hud.strip")
    private let trayItem = NSTouchBarItem.Identifier("dev.jay.dsh.hud.tray")
    private var bar: NSTouchBar?
    private var hud: HUDView?
    private var timer: Timer?
    private var presented = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let touchBar = NSTouchBar()
        touchBar.delegate = self
        touchBar.defaultItemIdentifiers = [mainItem]
        bar = touchBar
        presented = presentSystemModal(touchBar, tray: trayItem)
        BeaconServer.shared.start()

        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self else { return }
            if !self.presented, let bar = self.bar {
                self.presented = presentSystemModal(bar, tray: self.trayItem)
            }
            self.hud?.render(FeedReader.read())
        }
        timer?.fire()
    }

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
        presented = presentSystemModal(bar, tray: trayItem)
    }

    @objc func openWebUI() {
        NSWorkspace.shared.open(AppConfig.webURL)
    }
}

// MARK: - Entry point

_ = NSApplication.shared

let arguments = CommandLine.arguments
if let index = arguments.firstIndex(of: "--snapshot"), index + 1 < arguments.count {
    exit(snapshot(to: arguments[index + 1], demo: arguments.contains("--demo")))
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
