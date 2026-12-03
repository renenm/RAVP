import AppKit
import WebKit

private let uiURL = URL(string: "ravp://ui/index.html")!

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
        let mime = ["html": "text/html", "js": "text/javascript", "css": "text/css"][file.pathExtension]
        guard let mime, let bytes = try? Data(contentsOf: file),
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": mime + "; charset=utf-8", "Access-Control-Allow-Origin": "*"]) else {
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
        if method == "pickFolder" {
            let picker = NSOpenPanel()
            picker.canChooseFiles = false
            picker.canChooseDirectories = true
            picker.canCreateDirectories = true
            picker.allowsMultipleSelection = false
            picker.prompt = "Select Document Root"
            picker.begin { response in
                replyHandler(response == .OK ? picker.url?.path ?? "" : "", nil)
            }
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
                case "start", "stop", "trust", "open", "logs", "archive", "restore":
                    let id = try decoder.decode(ProjectAction.self, from: payload).id
                    switch method {
                    case "start": try self.engine.start(id)
                    case "stop": try self.engine.stop(id)
                    case "archive": try self.engine.archive(id)
                    case "restore": try self.engine.restore(id)
                    case "trust": try self.engine.trust(id)
                    case "open":
                        let view = try self.engine.view(id)
                        guard view.running else { throw Failure("Start the project before opening it.") }
                        let url = view.project.url
                        DispatchQueue.main.async { NSWorkspace.shared.open(url) }
                    default:
                        let path = try self.engine.view(id).logs
                        DispatchQueue.main.async { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                    }
                case "changeDatabase":
                    try self.engine.changeDatabase(decoder.decode(DatabaseEdit.self, from: payload))
                case "editProject":
                    try self.engine.edit(decoder.decode(ProjectEdit.self, from: payload))
                case "syncHosts":
                    try self.engine.syncHosts()
                case "install":
                    try self.engine.install(decoder.decode(RuntimeInstall.self, from: payload).formula)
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
        view.load(URLRequest(url: uiURL))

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
        window.makeKeyAndOrderFront(nil)
        self.window = window
        NSApp.activate()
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
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit RAVP", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        application.mainMenu = menu
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}
