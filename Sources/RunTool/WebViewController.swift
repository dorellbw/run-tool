import AppKit
import WebKit

class EditableWebView: WKWebView {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.modifierFlags.contains(.command) else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers {
        case "a": return NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: self)
        case "c": return NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self)
        case "v": return NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self)
        case "x": return NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self)
        case "z": return NSApp.sendAction(Selector(("undo:")), to: nil, from: self)
        default:  return super.performKeyEquivalent(with: event)
        }
    }
}

class WebViewController: NSViewController, WKScriptMessageHandler, WKUIDelegate, WKNavigationDelegate {
    private var webView: EditableWebView!

    // MARK: - View lifecycle

    override func loadView() {
        let config = WKWebViewConfiguration()
        config.userContentController.add(self, name: "runTool")
        config.userContentController.add(self, name: "log")  // JS console bridge

        webView = EditableWebView(frame: .zero, configuration: config)
        webView.uiDelegate = self
        webView.navigationDelegate = self
        view = webView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        loadUI()
        setupProcessManager()
    }

    // MARK: - UI loading

    private func loadUI() {
        // SPM flat bundles may have nil resourceURL — fall back to bundleURL
        let base = Bundle.module.resourceURL ?? Bundle.module.bundleURL
        let indexURL = base.appendingPathComponent("index.html")
        guard let html = try? String(contentsOf: indexURL, encoding: .utf8) else {
            print("RunTool: could not read index.html from \(indexURL.path)")
            return
        }
        webView.loadHTMLString(html, baseURL: indexURL.deletingLastPathComponent())
    }

    // MARK: - Process manager wiring

    private func setupProcessManager() {
        let pm = ProcessManager.shared

        pm.onOutput = { [weak self] id, line in
            let escaped = line
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "`", with: "\\`")
                .replacingOccurrences(of: "\r", with: "")
            self?.webView.evaluateJavaScript("appendLog(`\(id)`, `\(escaped)`)")
        }

        pm.onStatusChange = { [weak self] id, isRunning in
            self?.webView.evaluateJavaScript("updateStatus(`\(id)`, \(isRunning))")
        }
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        debugLog("RunTool [nav]: page load finished")
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        debugLog("RunTool [nav]: didFail — \(error)")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        debugLog("RunTool [nav]: didFailProvisional — \(error)")
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        debugLog("RunTool [nav]: web content process terminated — reloading")
        loadUI()
    }

    // MARK: - JS → Swift messages

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        // JS console.log bridge
        if message.name == "log" {
            print("RunTool [js]: \(message.body)")
            return
        }

        guard let body = message.body as? [String: Any],
              let action = body["action"] as? String
        else {
            print("RunTool [msg]: unreadable message — \(message.body)")
            return
        }
        print("RunTool [msg]: \(action)")

        let pm = ProcessManager.shared
        let cs = ConfigStore.shared

        switch action {
        case "ready":
            sendInitialState()

        case "start":
            if let id = body["id"] as? String { pm.start(id: id) }

        case "stop":
            if let id = body["id"] as? String { pm.stop(id: id) }

        case "getLog":
            if let id = body["id"] as? String {
                let lines = pm.outputLines(id: id)
                if let data = try? JSONSerialization.data(withJSONObject: lines),
                   let json = String(data: data, encoding: .utf8) {
                    webView.evaluateJavaScript("setLog(`\(id)`, \(json))")
                }
            }

        case "addService":
            guard let name = body["name"] as? String,
                  let command = body["command"] as? String,
                  let cwd = body["cwd"] as? String
            else { return }
            let group = body["group"] as? String
            let logFile = body["logFile"] as? String
            let stopCommand = body["stopCommand"] as? String
            let startOnLaunch = (body["startOnLaunch"] as? Bool) ?? false
            let startDelay = (body["startDelay"] as? Int) ?? 0
            let newConfig = ServiceConfig(name: name, command: command, cwd: cwd,
                                          group: group, logFile: logFile,
                                          stopCommand: stopCommand, startOnLaunch: startOnLaunch,
                                          startDelay: startDelay)
            var configs = cs.load()
            configs.append(newConfig)
            cs.save(configs)
            pm.load(configs: configs)
            sendInitialState()

        case "updateService":
            guard let id = body["id"] as? String,
                  let name = body["name"] as? String,
                  let command = body["command"] as? String,
                  let cwd = body["cwd"] as? String
            else { return }
            let group = body["group"] as? String
            let logFile = body["logFile"] as? String
            let stopCommand = body["stopCommand"] as? String
            let startOnLaunch = (body["startOnLaunch"] as? Bool) ?? false
            let startDelay = (body["startDelay"] as? Int) ?? 0
            var configs = cs.load()
            if let idx = configs.firstIndex(where: { $0.id == id }) {
                configs[idx] = ServiceConfig(id: id, name: name, command: command, cwd: cwd,
                                             group: group, logFile: logFile,
                                             stopCommand: stopCommand, startOnLaunch: startOnLaunch,
                                             startDelay: startDelay)
            }
            cs.save(configs)
            pm.load(configs: configs)
            sendInitialState()

        case "reorderServices":
            // [{id, group}] — full ordered list, may include group changes from drag-drop
            guard let items = body["services"] as? [[String: String]] else { return }
            let configs = cs.load()
            let reordered = items.compactMap { item -> ServiceConfig? in
                guard let id = item["id"],
                      var config = configs.first(where: { $0.id == id })
                else { return nil }
                config.group = item["group"]?.isEmpty == false ? item["group"] : nil
                return config
            }
            cs.save(reordered)
            pm.load(configs: reordered)
            sendInitialState()

        case "startGroup":
            if let groupName = body["group"] as? String {
                cs.load()
                    .filter { $0.group == groupName }
                    .forEach { pm.scheduleStart(id: $0.id) }
            }

        case "stopGroup":
            if let groupName = body["group"] as? String {
                cs.load()
                    .filter { $0.group == groupName }
                    .forEach { pm.stop(id: $0.id) }
            }

        case "deleteService":
            if let id = body["id"] as? String {
                pm.stop(id: id)
                var configs = cs.load()
                configs.removeAll { $0.id == id }
                cs.save(configs)
                pm.load(configs: configs)
                sendInitialState()
            }

        case "openLogFile":
            if let id = body["id"] as? String,
               let config = cs.load().first(where: { $0.id == id }),
               let logPath = config.logFile {
                let expanded = (logPath as NSString).expandingTildeInPath
                NSWorkspace.shared.open(URL(fileURLWithPath: expanded))
            }

        case "setDebug":
            debugLoggingEnabled = (body["enabled"] as? Bool) == true
            debugLog("RunTool: debug logging \(debugLoggingEnabled ? "on" : "off")")

        case "setBPM":
            if let bpm = body["bpm"] as? Double {
                NotificationCenter.default.post(
                    name: .runToolBPMChanged,
                    object: nil,
                    userInfo: ["bpm": bpm]
                )
            }

        case "setAnim":
            if let enabled = body["enabled"] as? Bool {
                NotificationCenter.default.post(
                    name: .runToolAnimChanged,
                    object: nil,
                    userInfo: ["enabled": enabled]
                )
            }

        case "quit":
            NSApplication.shared.terminate(nil)

        default:
            break
        }
    }

    // MARK: - Swift → JS

    private func sendInitialState() {
        let cs = ConfigStore.shared
        let pm = ProcessManager.shared
        let state = cs.load().map { config -> [String: Any] in
            [
                "id": config.id,
                "name": config.name,
                "command": config.command,
                "cwd": config.cwd,
                "group": config.group ?? "",
                "logFile": config.logFile ?? "",
                "stopCommand": config.stopCommand ?? "",
                "startOnLaunch": config.startOnLaunch,
                "startDelay": config.startDelay,
                "isRunning": pm.isRunning(id: config.id)
            ]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: state),
              let json = String(data: data, encoding: .utf8)
        else { return }
        webView.evaluateJavaScript("init(\(json))")

        let storedBPM = UserDefaults.standard.double(forKey: "bpm")
        let bpm = storedBPM > 0 ? storedBPM : 120.0
        let animEnabled = UserDefaults.standard.object(forKey: "animEnabled") as? Bool ?? true
        #if DEBUG
        let version = "\"\(buildVersion)-debug\""
        #else
        let version = "\"\(buildVersion)\""
        #endif
        webView.evaluateJavaScript("setPrefs(\(bpm), \(animEnabled), \(version))")
    }

    // MARK: - WKUIDelegate (handle window.confirm)

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        completionHandler(alert.runModal() == .alertFirstButtonReturn)
    }
}
