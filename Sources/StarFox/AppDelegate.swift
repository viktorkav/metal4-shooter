import Cocoa

@available(macOS 26.0, *)
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow!
    private var gameView: GameView!

    private var activityToken: (any NSObjectProtocol)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMainMenu()

        // Impede App Nap/throttle do runloop com janela ocluída (jogo em tempo real).
        activityToken = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .latencyCritical, .idleSystemSleepDisabled],
            reason: "Gameplay em tempo real"
        )

        let rect = NSRect(x: 0, y: 0, width: 1280, height: 720)
        window = NSWindow(
            contentRect: rect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Star Kimi K3"
        window.minSize = NSSize(width: 960, height: 540)
        window.center()

        gameView = GameView(frame: window.contentLayoutRect)
        gameView.autoresizingMask = [.width, .height]
        window.contentView?.addSubview(gameView)
        window.delegate = self
        window.makeFirstResponder(gameView)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        window.acceptsMouseMovedEvents = true
        NSApplication.shared.activate(ignoringOtherApps: true)

        // Monitor local: teclas chegam ao jogo independente do primeiro respondedor.
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self, let gv = self.gameView else { return event }
            if !event.isARepeat {
                if event.type == .keyDown { gv.handleKeyDown(event.keyCode) }
                else { gv.handleKeyUp(event.keyCode) }
            }
            return event
        }

        gameView.start(snapshotPath: snapshotPath, snapshotFrame: snapshotFrame)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func windowDidBecomeKey(_ notification: Notification) {
        window.makeFirstResponder(gameView)
    }

    private func buildMainMenu() {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Star Kimi K3", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        NSApplication.shared.mainMenu = mainMenu
    }
}
