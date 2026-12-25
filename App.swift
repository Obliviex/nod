import AppKit
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let shared = Shared()
    private var pill: PillWindow!
    private var item: NSStatusItem!
    private var window: NSWindow?
    private var watching: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        pill = PillWindow(shared.unlocker)
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        // typing and pasting in text fields goes through an Edit menu, even one that is never seen
        let edit = NSMenu(title: "Edit")
        for (t, a, k) in [("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"), ("Paste", #selector(NSText.paste(_:)), "v"),
                          ("Select All", #selector(NSText.selectAll(_:)), "a"), ("Close", #selector(NSWindow.performClose(_:)), "w")] { edit.addItem(withTitle: t, action: a, keyEquivalent: k) }
        let main = NSMenu(), holder = NSMenuItem()
        holder.submenu = edit
        main.addItem(NSMenuItem())
        main.addItem(holder)
        NSApp.mainMenu = main

        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        RunLoop.main.add(timer, forMode: .common)
        let placeTimer = Timer(timeInterval: 300, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.shared.places.refresh() } }
        RunLoop.main.add(placeTimer, forMode: .common)
        refresh()
        if !shared.prefs.ready { showWindow() } else if !AXIsProcessTrusted() || !Camera.allowed {
            showWindow()
            openAtStart()
        } else { openAtStart() }
        shared.updates.start()
    }
    private func openAtStart() {
        Task {
            _ = await shared.openVault("turn on face unlock")
            if shared.vault.people.contains(where: \.outdated) { showWindow() }
        }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool { showWindow(); return false }

    private func refresh() {
        item.isVisible = shared.prefs.menuBar
        let paused = shared.unlocker.pausedBecause
        item.button?.image = NSImage(systemSymbolName: paused == nil ? "face.smiling" : "face.dashed", accessibilityDescription: paused == nil ? "Nod, ready" : "Nod, paused")
        item.button?.toolTip = paused ?? "Ready"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let paused = shared.unlocker.pausedBecause
        menu.addItem(withTitle: paused.map { "Paused: \($0)" } ?? "Ready to unlock", action: nil, keyEquivalent: "")
        if shared.places.on { menu.addItem(withTitle: shared.places.trustedNow ? "You're in a trusted place" : "This place isn't trusted", action: nil, keyEquivalent: "") }
        menu.addItem(.separator())
        if shared.vault.exists, !shared.vault.isOpen { menu.addItem(withTitle: "Turn On with Touch ID…", action: #selector(unlockVault), keyEquivalent: "").target = self }
        menu.addItem(withTitle: shared.prefs.ready ? "Settings…" : "Set Up Nod…", action: #selector(showWindow), keyEquivalent: ",").target = self
        if shared.updates.status.menu == nil { menu.addItem(shared.updates.status) }
        menu.addItem(withTitle: "Quit Nod", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }
    @objc private func unlockVault() { Task { _ = await shared.openVault("turn on face unlock") } }

    @objc func showWindow() {
        if window?.isVisible != true {
            let view = shared.prefs.ready
                ? AnyView(Settings(shared: shared, vault: shared.vault, prefs: shared.prefs, places: shared.places, unlocker: shared.unlocker))
                : AnyView(Welcome(shared: shared, close: { [weak self] in self?.window?.close() }, vault: shared.vault, prefs: shared.prefs))
            let w = NSWindow(contentViewController: NSHostingController(rootView: view))
            w.title = "Nod"
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.styleMask.insert(.fullSizeContentView)
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.appearance = NSAppearance(named: .darkAqua)
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

@main
struct Main {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
