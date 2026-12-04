import AppKit
import WebKit

private let uiURL = URL(string: "ravp://ui/index.html")!

private enum Appearance: String {
    case system, light, dark

    static var current: Appearance {
        Appearance(rawValue: UserDefaults.standard.string(forKey: "appearance") ?? "") ?? .system
    }

    func apply() {
        switch self {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

final class Assets: NSObject, WKURLSchemeHandler {
    let root: URL
    init(_ root: URL) { self.root = root }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, url.host == "ui" else {
            task.didFailWithError(URLError(.unsupportedURL))
            return
        }
        let parts = url.path.split(separator: "/")
        guard parts.count == 1 && parts[0] == "index.html" ||
                parts.count == 2 && parts[0] == "assets" && parts[1].range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil
        else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let file = root.appendingPathComponent(parts.joined(separator: "/"))
        let mime = ["html": "text/html; charset=utf-8", "js": "text/javascript; charset=utf-8",
                    "css": "text/css; charset=utf-8", "png": "image/png"][file.pathExtension]
        guard let mime, let bytes = try? Data(contentsOf: file),
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": mime, "Access-Control-Allow-Origin": "*"]) else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        task.didReceive(response)
        task.didReceive(bytes)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

final class Bridge: NSObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate {
    let engine: Engine
    private let queue = DispatchQueue(label: "ravp.engine", qos: .userInitiated)

    init(_ engine: Engine) { self.engine = engine }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard message.frameInfo.isMainFrame, message.frameInfo.request.url == uiURL,
              let body = message.body as? [String: Any], let method = body["method"] as? String else {
            replyHandler(nil, "Invalid application request.")
            return
        }
        let data = body["data"] as? [String: Any] ?? [:]
        if method == "appearance" {
            if let value = data["value"] as? String, let appearance = Appearance(rawValue: value) {
                UserDefaults.standard.set(appearance.rawValue, forKey: "appearance")
                appearance.apply()
            }
            replyHandler(Appearance.current.rawValue, nil)
            return
        }
        if method == "copy", let value = data["value"] as? String {
            NSPasteboard.general.clearContents()
            replyHandler(NSPasteboard.general.setString(value, forType: .string), nil)
            return
        }
        if method == "openHomebrew" {
            let help = data["permissions"] as? Bool == true ? "https://docs.brew.sh/Support-Tiers" : "https://brew.sh/"
            NSWorkspace.shared.open(URL(string: help)!)
            replyHandler(true, nil)
            return
        }
        if method == "pickFolder" {
            let picker = NSOpenPanel()
            picker.canChooseFiles = false
            picker.canChooseDirectories = true
            picker.canCreateDirectories = true
            picker.allowsMultipleSelection = false
            picker.prompt = "Choose Folder"
            if let path = data["folder"] as? String, !path.isEmpty { picker.directoryURL = URL(fileURLWithPath: path) }
            let selected: (NSApplication.ModalResponse) -> Void = { response in
                replyHandler(response == .OK ? picker.url?.path ?? "" : "", nil)
            }
            if let window = NSApp.keyWindow { picker.beginSheetModal(for: window, completionHandler: selected) }
            else { picker.begin(completionHandler: selected) }
            return
        }

        queue.async {
            do {
                let payload = try JSONSerialization.data(withJSONObject: body["data"] ?? [:])
                let decoder = JSONDecoder()
                switch method {
                case "snapshot":
                    break
                case "create":
                    let id = try self.engine.create(decoder.decode(ProjectDraft.self, from: payload))
                    let result = try self.json(self.engine.snapshot())
                    DispatchQueue.main.async { replyHandler(["id": id.uuidString, "snapshot": result], nil) }
                    return
                case "start", "stop", "trust", "open", "logs", "showFolder", "archive", "restore":
                    let id = try decoder.decode(ProjectAction.self, from: payload).id
                    switch method {
                    case "start": try self.engine.start(id)
                    case "stop": try self.engine.stop(id)
                    case "archive": try self.engine.archive(id)
                    case "restore": try self.engine.restore(id)
                    case "trust": try self.engine.trust(id)
                    case "open":
                        let view = try self.engine.view(id)
                        guard view.running else { throw Failure("Start the instance before opening it in your browser.") }
                        let url = view.project.url
                        DispatchQueue.main.async { NSWorkspace.shared.open(url) }
                    case "showFolder":
                        let path = try self.engine.view(id).project.folder
                        DispatchQueue.main.async { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                    default:
                        let path = try self.engine.view(id).logs
                        DispatchQueue.main.async { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                    }
                case "changeDatabase":
                    try self.engine.changeDatabase(decoder.decode(DatabaseEdit.self, from: payload))
                case "editProject":
                    try self.engine.edit(decoder.decode(ProjectEdit.self, from: payload))
                case "refreshComponents":
                    try self.engine.refreshComponents()
                case "install":
                    try self.engine.install(decoder.decode(RuntimeInstall.self, from: payload).formula)
                case "installLog":
                    let log = self.engine.installLog(try decoder.decode(RuntimeInstall.self, from: payload).formula)
                    guard FileManager.default.fileExists(atPath: log.path) else { throw Failure("There is no installation log yet.") }
                    DispatchQueue.main.async { NSWorkspace.shared.open(log) }
                default:
                    throw Failure("Unknown application request.")
                }
                let result = try self.json(self.engine.snapshot())
                DispatchQueue.main.async { replyHandler(result, nil) }
            } catch {
                DispatchQueue.main.async { replyHandler(nil, error.localizedDescription) }
            }
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.request.url == uiURL && action.targetFrame?.isMainFrame == true ? .allow : .cancel)
    }

    func shutdown(_ application: NSApplication) {
        queue.async {
            self.engine.stopAll()
            DispatchQueue.main.async { application.reply(toApplicationShouldTerminate: true) }
        }
    }

    private func json(_ snapshot: Snapshot) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot))
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?
    private weak var webView: WKWebView?
    private var bridge: Bridge?

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            try launch()
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
            NSApp.terminate(nil)
        }
    }

    private func launch() throws {
        guard let root = Bundle.main.resourceURL?.appendingPathComponent("web"),
              FileManager.default.fileExists(atPath: root.appendingPathComponent("index.html").path) else {
            throw Failure("RAVP’s frontend is missing from the application bundle.")
        }
        let engine = try Engine()
        let bridge = Bridge(engine)
        self.bridge = bridge
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(Assets(root), forURLScheme: "ravp")
        config.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: "ravp")
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = bridge
        self.webView = view
        Appearance.current.apply()

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 730),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "RAVP"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.minSize = NSSize(width: 720, height: 570)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.center()
        window.setFrameAutosaveName("RAVP")
        window.makeKeyAndOrderFront(nil)
        self.window = window
        view.load(URLRequest(url: uiURL))
        NSApp.activate()
    }

    @objc func showSettings(_ sender: Any?) { send("settings") }
    @objc func newInstance(_ sender: Any?) { send("new-instance") }

    private func send(_ action: String) {
        window?.makeKeyAndOrderFront(nil)
        webView?.evaluateJavaScript("window.dispatchEvent(new Event('ravp:\(action)'))", completionHandler: nil)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let bridge else { return .terminateNow }
        bridge.shutdown(sender)
        return .terminateLater
    }
}

@main
struct RAVPApplication {
    static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.setActivationPolicy(.regular)
        let menu = NSMenu()
        let appMenuItem = NSMenuItem()
        menu.addItem(appMenuItem)
        let appMenu = NSMenu(title: "RAVP")
        appMenu.addItem(withTitle: "About RAVP", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Settings…", action: #selector(AppDelegate.showSettings(_:)), keyEquivalent: ",").target = delegate
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit RAVP", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu

        let file = NSMenuItem()
        menu.addItem(file)
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "New Server Instance…", action: #selector(AppDelegate.newInstance(_:)), keyEquivalent: "n").target = delegate
        file.submenu = fileMenu

        let edit = NSMenuItem()
        menu.addItem(edit)
        let editMenu = NSMenu(title: "Edit")
        for (title, action, shortcut) in [("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"),
                                          ("Select All", "selectAll:", "a")] {
            editMenu.addItem(withTitle: title, action: NSSelectorFromString(action), keyEquivalent: shortcut)
        }
        edit.submenu = editMenu
        application.mainMenu = menu
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}
