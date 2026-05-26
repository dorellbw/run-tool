import AppKit

class AppDelegate: NSObject, NSApplicationDelegate {
    var statusBarController: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let configs = ConfigStore.shared.load()
        ProcessManager.shared.load(configs: configs)

        statusBarController = StatusBarController()

        for config in configs where config.startOnLaunch {
            ProcessManager.shared.scheduleStart(id: config.id)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        ProcessManager.shared.stopAll()
    }
}
