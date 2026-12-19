import AppKit

@main
@MainActor
final class QuotaTrayAppDelegate: NSObject, NSApplicationDelegate {
    private var store: DashboardStore?
    private var menuBarController: MenuBarController?
    private var t3WidgetController: T3WidgetController?

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = QuotaTrayAppDelegate()
        app.delegate = delegate
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let store = DashboardStore()
        self.store = store
        let tray = MenuBarController(store: store)
        self.menuBarController = tray
        self.t3WidgetController = T3WidgetController(store: store, tray: tray)
    }
}
