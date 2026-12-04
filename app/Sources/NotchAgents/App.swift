import AppKit
import Combine
import SwiftUI

final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = Store()
    private var panel: NotchPanel!
    private var hosting: NSHostingView<NotchView>!
    private var bag = Set<AnyCancellable>()
    /// The last frontmost app that isn't the notch: where focus goes back to when the panel collapses.
    private var previousApp: NSRunningApplication? = NSWorkspace.shared.frontmostApplication

    func applicationDidFinishLaunching(_ notification: Notification) {
        panel = NotchPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                           backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]

        rebuild()
        store.objectWillChange
            .sink { [weak self] _ in Task { @MainActor in self?.layout() } }
            .store(in: &bag)
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.rebuild() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                          object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            Task { @MainActor in self?.previousApp = app }
        }
        store.onWillExpand = { [weak self] in
            guard let self, let screen = self.screen else { return }
            self.shrinkTask?.cancel()
            self.setPanel(self.expandedSize, on: screen)
        }
        panel.orderFrontRegardless()
        store.start()
    }

    /// The app keeps running even when switched off (the LaunchAgent keeps it alive), so opening it from
    /// Applications only reactivates the process: this is where it switches back on.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        store.powerOn()
        rebuild()
        panel.orderFrontRegardless()
        return false
    }

    /// The screen with a notch, if there is one, or the main screen.
    private var screen: NSScreen? {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main
    }

    private func notchSize(_ screen: NSScreen) -> CGSize {
        let top = screen.safeAreaInsets.top
        guard top > 0, let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea else {
            return CGSize(width: 150, height: 28)   // no notch: a pill at the top of the screen
        }
        return CGSize(width: screen.frame.width - l.width - r.width, height: top)
    }

    private func rebuild() {
        guard let screen else { return }
        hosting = NSHostingView(rootView: NotchView(store: store, notch: notchSize(screen)))
        hosting.sizingOptions = []
        hosting.autoresizingMask = [.width, .height]
        let container = NSView()
        hosting.frame = container.bounds
        container.addSubview(hosting)
        panel.contentView = container
        setPanel(store.expanded ? expandedSize : collapsedSize(screen), on: screen)
    }

    // The animation happens in SwiftUI, inside a transparent window of fixed size.
    // The window grows before expanding and only shrinks once the collapse animation ends,
    // so it doesn't cover the screen for nothing while the panel is closed.
    private let expandedSize = CGSize(width: NotchView.expandedWidth, height: 560)
    private var shrinkTask: Task<Void, Never>?

    private func collapsedSize(_ screen: NSScreen) -> CGSize {
        let n = notchSize(screen)
        // switched off: just the notch, without the side wings (the rest of the window must not catch clicks)
        if !store.power { return CGSize(width: ceil(n.width / 2) * 2, height: ceil(n.height)) }
        // even width: keeps the center on the same pixel as the expanded window
        return CGSize(width: ceil((n.width + NotchView.wing * 2) / 2) * 2, height: ceil(n.height))
    }

    private func setPanel(_ size: CGSize, on screen: NSScreen) {
        let frame = NSRect(x: (screen.frame.midX - size.width / 2).rounded(),
                           y: screen.frame.maxY - size.height,
                           width: size.width, height: size.height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    private func layout() {
        guard let screen else { return }
        shrinkTask?.cancel()
        if store.expanded {
            setPanel(expandedSize, on: screen)
            if store.replyingTo != nil { panel.makeKey() }
        } else {
            restoreFocus()
            shrinkTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 700_000_000)
                guard let self, !Task.isCancelled, !self.store.expanded, let screen = self.screen else { return }
                self.setPanel(self.collapsedSize(screen), on: screen)
                // If the panel still holds the keyboard, hand it back to the frontmost app.
                if self.panel.isKeyWindow { self.releaseKey() }
            }
        }
    }

    /// Second attempt, after the animation: if the panel still holds the keyboard, give it back again.
    private func releaseKey() { restoreFocus() }

    /// On collapse, returns the keyboard to wherever it was before the click on the notch (the panel doesn't
    /// activate the app, but it becomes the key window when clicked and keeps the focus after closing).
    private func restoreFocus() {
        guard !LoginWindow.anyOpen else { return }   // the focus belongs to the login window, not to the previous app
        guard panel.isKeyWindow || NSApp.isActive, let app = previousApp, !app.isTerminated else { return }
        // The previous app is still "active" (the panel doesn't activate the notch), so just asking it to activate
        // changes nothing and the keyboard stays stuck in the panel. Activating the notch for an instant and then yielding
        // makes a real app switch: the previous window becomes key again, cursor in place. The panel never leaves the screen.
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async {
            NSApp.yieldActivation(to: app)
            app.activate()
        }
    }
}

@main
enum Main {
    /// Never visible (the app has no menu bar), but without it ⌘V, ⌘C and ⌘A don't work in text fields.
    @MainActor private static func editMenu() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let item = NSMenuItem(), main = NSMenu()
        item.submenu = edit
        main.addItem(item)
        return main
    }

    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.mainMenu = editMenu()
        app.run()
    }
}
