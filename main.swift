import Cocoa
import Carbon.HIToolbox
import ServiceManagement

// MARK: - Yüzen düğme (hep en üstte)
final class FloatingButtonView: NSView {
    var onClick: (() -> Void)?
    var onMoved: ((NSPoint) -> Void)?
    var onMenu: ((NSEvent, NSView) -> Void)?
    private var dragStart: NSPoint?
    private var windowStart: NSPoint?
    private var dragged = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = frame.width / 2
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        let icon = NSImageView(frame: bounds.insetBy(dx: 10, dy: 10))
        icon.image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "QuickShot")
        icon.symbolConfiguration = .init(pointSize: 18, weight: .medium)
        icon.contentTintColor = .white
        icon.autoresizingMask = [.width, .height]
        addSubview(icon)
        toolTip = NSLocalizedString("capture", comment: "") + "  (⌥0)"
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }

    override func rightMouseDown(with event: NSEvent) { onMenu?(event, self) }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            dragStart = nil
            onMenu?(event, self)
            return
        }
        dragStart = NSEvent.mouseLocation
        windowStart = window?.frame.origin
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart, let origin = windowStart, let window else { return }
        let now = NSEvent.mouseLocation
        let dx = now.x - start.x, dy = now.y - start.y
        if !dragged && hypot(dx, dy) < 3 { return }
        dragged = true
        window.setFrameOrigin(NSPoint(x: origin.x + dx, y: origin.y + dy))
    }

    override func mouseUp(with event: NSEvent) {
        guard dragStart != nil else { return }
        if dragged, let window { onMoved?(window.frame.origin) } else { onClick?() }
        dragStart = nil
        dragged = false
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var statusMenu: NSMenu!
    private var hotKeyRef: EventHotKeyRef?
    private var capturing = false
    private var loginItem: NSMenuItem!
    private var floatingItem: NSMenuItem!
    private var floatingPanel: NSPanel?

    private let floatingKey = "showFloatingButton"
    private let floatingPosKey = "floatingButtonOrigin"

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: [floatingKey: true])
        enableLaunchAtLoginOnFirstRun()
        setupMenu()
        registerHotKey()
        if UserDefaults.standard.bool(forKey: floatingKey) { showFloatingButton() }
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        // İlk açılışta Ekran Kaydı izni ister (yalnızca bir kez)
        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
    }

    // MARK: - Menü çubuğu
    private func setupMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "camera.viewfinder",
                                           accessibilityDescription: "QuickShot")
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: NSLocalizedString("capture", comment: "") + "  (⌥0)", action: #selector(capture), keyEquivalent: ""))
        menu.addItem(.separator())
        floatingItem = NSMenuItem(title: NSLocalizedString("floatingButton", comment: ""), action: #selector(toggleFloating), keyEquivalent: "")
        floatingItem.state = UserDefaults.standard.bool(forKey: floatingKey) ? .on : .off
        menu.addItem(floatingItem)
        loginItem = NSMenuItem(title: NSLocalizedString("launchAtLogin", comment: ""), action: #selector(toggleLogin), keyEquivalent: "")
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(loginItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: NSLocalizedString("quit", comment: ""), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        menu.items.forEach { if $0.action != #selector(NSApplication.terminate(_:)) { $0.target = self } }
        menu.delegate = self
        statusMenu = menu
        statusItem.menu = menu
    }

    func menuWillOpen(_ menu: NSMenu) {
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        floatingItem.state = UserDefaults.standard.bool(forKey: floatingKey) ? .on : .off
    }

    // Menü çubuğu simgesi çentiğin/kalabalığın arkasında kalabilir; uygulama Spotlight,
    // Launchpad veya Finder'dan yeniden açılınca menü fare imlecinin yanında açılır.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !UserDefaults.standard.bool(forKey: floatingKey) {
            UserDefaults.standard.set(true, forKey: floatingKey)
            showFloatingButton()
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
            self.statusMenu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
        return false
    }

    // MARK: - Yüzen düğme
    @objc private func toggleFloating() {
        let show = !UserDefaults.standard.bool(forKey: floatingKey)
        UserDefaults.standard.set(show, forKey: floatingKey)
        floatingItem.state = show ? .on : .off
        if show { showFloatingButton() } else { floatingPanel?.orderOut(nil) }
    }

    private func showFloatingButton() {
        if floatingPanel == nil {
            let size: CGFloat = 44
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: size, height: size),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.level = .floating
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            let view = FloatingButtonView(frame: NSRect(x: 0, y: 0, width: size, height: size))
            view.onClick = { [weak self] in self?.capture() }
            view.onMenu = { [weak self] event, view in
                guard let menu = self?.statusMenu else { return }
                NSMenu.popUpContextMenu(menu, with: event, for: view)
            }
            view.onMoved = { [weak self] origin in
                guard let self else { return }
                UserDefaults.standard.set(NSStringFromPoint(origin), forKey: self.floatingPosKey)
                self.keepFloatingOnScreen()
            }
            panel.contentView = view
            floatingPanel = panel
            if let saved = UserDefaults.standard.string(forKey: floatingPosKey) {
                panel.setFrameOrigin(NSPointFromString(saved))
            } else if let visible = NSScreen.main?.visibleFrame {
                panel.setFrameOrigin(NSPoint(x: visible.maxX - size - 20, y: visible.maxY - size - 20))
            }
        }
        keepFloatingOnScreen()
        floatingPanel?.orderFrontRegardless()
    }

    // Ekran çözünürlüğü/düzeni değişince ya da ekran dışına sürüklenince düğmeyi görünür alana geri getirir.
    private func keepFloatingOnScreen() {
        guard let panel = floatingPanel else { return }
        let frame = panel.frame
        if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame.insetBy(dx: 10, dy: 10)) }) { return }
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: frame.midX, y: frame.midY)) }
            ?? NSScreen.main ?? NSScreen.screens[0]
        let v = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(x: min(max(frame.minX, v.minX), v.maxX - frame.width),
                                     y: min(max(frame.minY, v.minY), v.maxY - frame.height)))
        UserDefaults.standard.set(NSStringFromPoint(panel.frame.origin), forKey: floatingPosKey)
    }

    @objc private func screensChanged() { keepFloatingOnScreen() }

    private func enableLaunchAtLoginOnFirstRun() {
        let key = "didSetupLaunchAtLogin"
        guard !UserDefaults.standard.bool(forKey: key),
              Bundle.main.bundlePath.hasPrefix("/Applications/") else { return }
        do {
            try SMAppService.mainApp.register()
            UserDefaults.standard.set(true, forKey: key)
        } catch {
            NSLog("QuickShot login item error: \(error)")
        }
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSLog("QuickShot login item error: \(error)")
        }
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    // MARK: - Global kısayol (⌥0)
    private func registerHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, userData in
            let me = Unmanaged<AppDelegate>.fromOpaque(userData!).takeUnretainedValue()
            DispatchQueue.main.async { me.capture() }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)

        let id = EventHotKeyID(signature: OSType(0x5153_4854), id: 1) // 'QSHT'
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_0), UInt32(optionKey), id,
                                         GetApplicationEventTarget(), 0, &hotKeyRef)
        if status != noErr { NSLog("QuickShot: hotkey kaydedilemedi (\(status))") }
    }

    // MARK: - Yakalama
    @objc func capture() {
        guard !capturing else { return }
        capturing = true
        // Düğme ekran görüntüsüne girmesin
        let floatingVisible = floatingPanel?.isVisible == true
        floatingPanel?.orderOut(nil)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        // -i: fareyle alan seçimi, -c: panoya kopyala
        p.arguments = ["-i", "-c"]
        p.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { self?.finishCapture(restoreFloating: floatingVisible) }
        }
        do { try p.run() } catch { finishCapture(restoreFloating: floatingVisible) }
    }

    private func finishCapture(restoreFloating: Bool) {
        capturing = false
        if restoreFloating && UserDefaults.standard.bool(forKey: floatingKey) {
            floatingPanel?.orderFrontRegardless()
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
