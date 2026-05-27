import AppKit

class StatusBarController: NSObject {
    private var statusItem: NSStatusItem
    private var popover: NSPopover
    private var webViewController: WebViewController
    private var eventMonitor: Any?

    private var iconPrimary: NSImage?
    private var iconAlt: NSImage?
    private var iconIdle: NSImage?
    private var showingAlt = false
    private var animationTimer: Timer?
    private var bpm: Double = 120
    private var animationEnabled = true
    private var bpmSaveWork: DispatchWorkItem?

    override init() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        popover = NSPopover()
        webViewController = WebViewController()

        super.init()

        bpm = UserDefaults.standard.double(forKey: "bpm").nonZero ?? 120
        animationEnabled = UserDefaults.standard.object(forKey: "animEnabled") as? Bool ?? true

        iconPrimary = Self.loadIcon("app_icon", suffix: "")
        iconAlt = Self.loadIcon("app_icon", suffix: "_alt")
        iconIdle = Self.loadIcon("idle", suffix: "")

        if let button = statusItem.button {
            button.image = animationEnabled ? (iconIdle ?? iconPrimary) : iconPrimary
            button.imagePosition = .imageLeft
            button.action = #selector(togglePopover)
            button.target = self
        }

        popover.contentViewController = webViewController
        popover.contentSize = NSSize(width: 400, height: 520)
        popover.behavior = .transient
        popover.animates = false  // skip NSPopover's fade/scale so it opens instantly

        // Pre-warm the WKWebView (loadView + content process + index.html) at launch
        // so the first click doesn't pay the full browser-engine startup cost.
        _ = webViewController.view

        eventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            if self?.popover.isShown == true {
                self?.popover.performClose(nil)
            }
        }

        NotificationCenter.default.addObserver(self, selector: #selector(updateCount),
                                               name: .runToolStatusChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleBPMChanged(_:)),
                                               name: .runToolBPMChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleAnimChanged(_:)),
                                               name: .runToolAnimChanged, object: nil)
    }

    deinit {
        if let monitor = eventMonitor { NSEvent.removeMonitor(monitor) }
        NotificationCenter.default.removeObserver(self)
    }

    @objc func updateCount() {
        let count = ProcessManager.shared.runningCount
        statusItem.button?.title = count > 0 ? " \(count)" : ""
        if count > 0 { startAnimation() } else { stopAnimation(); if animationEnabled { statusItem.button?.image = iconIdle ?? iconPrimary } }
    }

    @objc func handleBPMChanged(_ note: Notification) {
        guard let newBPM = note.userInfo?["bpm"] as? Double, newBPM > 0 else { return }
        self.bpm = newBPM
        if animationTimer != nil {
            stopAnimation()
            startAnimation()
        }
        bpmSaveWork?.cancel()
        let work = DispatchWorkItem { UserDefaults.standard.set(self.bpm, forKey: "bpm") }
        bpmSaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    @objc func handleAnimChanged(_ note: Notification) {
        guard let enabled = note.userInfo?["enabled"] as? Bool else { return }
        animationEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "animEnabled")
        if animationEnabled {
            if ProcessManager.shared.runningCount > 0 { startAnimation() }
            else { statusItem.button?.image = iconIdle ?? iconPrimary }
        } else {
            stopAnimation()
        }
    }

    private func startAnimation() {
        statusItem.button?.image = iconPrimary
        guard animationEnabled, iconAlt != nil, animationTimer == nil else { return }
        animationTimer = Timer.scheduledTimer(withTimeInterval: 60.0 / bpm, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.showingAlt.toggle()
            self.statusItem.button?.image = self.showingAlt ? self.iconAlt : self.iconPrimary
        }
    }

    private func stopAnimation() {
        animationTimer?.invalidate()
        animationTimer = nil
        showingAlt = false
        statusItem.button?.image = iconPrimary
    }

    @objc func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
        } else if let button = statusItem.button {
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    // MARK: - Helpers

    private static func loadIcon(_ baseName: String, suffix: String) -> NSImage? {
        let base = Bundle.module.resourceURL ?? Bundle.module.bundleURL

        func loadRep(_ filename: String, logicalSize: CGFloat) -> NSBitmapImageRep? {
            guard let data = try? Data(contentsOf: base.appendingPathComponent(filename)),
                  let rep = NSBitmapImageRep(data: data) else { return nil }
            rep.size = NSSize(width: logicalSize, height: logicalSize)
            return rep
        }

        let img = NSImage()
        if let rep = loadRep("\(baseName)_18\(suffix).png", logicalSize: 18) { img.addRepresentation(rep) }
        if let rep = loadRep("\(baseName)_36\(suffix).png", logicalSize: 18) { img.addRepresentation(rep) }
        img.size = NSSize(width: 18, height: 18)
        img.isTemplate = true
        return img.representations.isEmpty ? nil : img
    }
}

private extension Double {
    /// Returns `self` if > 0, else `nil`. Used to treat UserDefaults' 0.0 default as absent.
    var nonZero: Double? { self > 0 ? self : nil }
}
