import Cocoa
import Carbon.HIToolbox
import ScreenCaptureKit
import ServiceManagement
import Vision

// MARK: - OCR (Norveççe / Türkçe / İngilizce, cihaz üzerinde)
enum OCR {
    static func recognize(_ image: CGImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        // Dil düzeltmesi Türkçe/Norveççe sözcükleri bozabiliyor (ılık→ilık, Østlandet→Øtlandet); kapalıyken daha isabetli
        request.usesLanguageCorrection = false
        request.automaticallyDetectsLanguage = true
        let supported = Set((try? request.supportedRecognitionLanguages()) ?? [])
        request.recognitionLanguages = ["nb-NO", "tr-TR", "en-US"].filter(supported.contains)
        guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else { return "" }
        var text = ""
        var previous: CGRect?
        for observation in request.results ?? [] {
            guard let line = observation.topCandidates(1).first?.string else { continue }
            let box = observation.boundingBox
            if let previous {
                // Satırlar arası boşluk büyükse yeni paragraf
                text += previous.minY - box.maxY > previous.height * 0.9 ? "\n\n" : "\n"
            }
            text += line
            previous = box
        }
        return text
    }
}

// MARK: - Kısa bildirim (imlecin yanında)
enum Toast {
    private static var panel: NSPanel?
    private static var label: NSTextField?
    private static var hideWork: DispatchWorkItem?

    static func show(_ message: String, duration: TimeInterval = 1.8) {
        if panel == nil {
            let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.level = .statusBar
            p.ignoresMouseEvents = true
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            let bg = NSVisualEffectView()
            bg.material = .hudWindow
            bg.state = .active
            bg.wantsLayer = true
            bg.layer?.cornerRadius = 10
            let l = NSTextField(labelWithString: "")
            l.font = .systemFont(ofSize: 13, weight: .medium)
            l.translatesAutoresizingMaskIntoConstraints = false
            bg.addSubview(l)
            NSLayoutConstraint.activate([
                l.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 14),
                l.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -14),
                l.centerYAnchor.constraint(equalTo: bg.centerYAnchor),
            ])
            p.contentView = bg
            panel = p
            label = l
        }
        guard let panel, let label else { return }
        label.stringValue = message
        let size = NSSize(width: ceil(label.intrinsicContentSize.width) + 28, height: 34)
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        let v = screen.visibleFrame
        let origin = NSPoint(x: min(max(mouse.x + 12, v.minX), v.maxX - size.width),
                             y: min(max(mouse.y - size.height - 12, v.minY), v.maxY - size.height))
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        hideWork?.cancel()
        let work = DispatchWorkItem { panel.orderOut(nil) }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }
}

// MARK: - Alan seçimi (macshot yöntemi)
// `screencapture -i` bazı tam ekran uygulamalarda fare hareket edince iptal oluyor.
// Bunun yerine ekran önce donduruluyor, seçim kendi panelimizde yapılıyor. Panel
// uygulamayı aktive etmiyor; böylece tam ekran uygulamanın Space'inden çıkılmıyor.
struct ScreenShot {
    let screen: NSScreen
    let image: CGImage
}

enum ScreenGrabber {
    @MainActor
    static func grabAllScreens() async throws -> [ScreenShot] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        // Yüzen düğme ve bildirim görüntüye girmesin
        let ownApps = content.applications.filter { $0.processID == getpid() }
        var shots: [ScreenShot] = []
        for screen in NSScreen.screens {
            let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            guard let display = content.displays.first(where: { $0.displayID == number?.uint32Value }) else { continue }
            let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
            let config = SCStreamConfiguration()
            config.width = Int(screen.frame.width * screen.backingScaleFactor)
            config.height = Int(screen.frame.height * screen.backingScaleFactor)
            config.showsCursor = false
            config.captureResolution = .best
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            shots.append(ScreenShot(screen: screen, image: image))
        }
        return shots
    }
}

final class SelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class SelectionView: NSView {
    var onFinish: ((NSRect?) -> Void)?
    private var start: NSPoint?
    private var selection = NSRect.zero
    private let dim = CAShapeLayer()
    private let border = CAShapeLayer()
    private let sizeLabel = NSTextField(labelWithString: "")

    init(frame: NSRect, image: CGImage) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.contents = image
        layer?.contentsGravity = .resize
        dim.fillRule = .evenOdd
        dim.fillColor = NSColor.black.withAlphaComponent(0.3).cgColor
        border.fillColor = nil
        border.strokeColor = NSColor.white.cgColor
        border.lineWidth = 1
        layer?.addSublayer(dim)
        layer?.addSublayer(border)
        sizeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        sizeLabel.textColor = .white
        sizeLabel.drawsBackground = true
        sizeLabel.backgroundColor = NSColor.black.withAlphaComponent(0.65)
        sizeLabel.isHidden = true
        addSubview(sizeLabel)
        updateLayers()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        // .activeAlways: uygulama aktif olmasa da (tam ekran uygulama önde) imleç güncellenir
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved, .cursorUpdate],
                                       owner: self))
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }
    override func mouseMoved(with event: NSEvent) { NSCursor.crosshair.set() }

    override func mouseDown(with event: NSEvent) {
        start = convert(event.locationInWindow, from: nil)
        selection = .zero
        updateLayers()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let p = convert(event.locationInWindow, from: nil)
        selection = NSRect(x: min(start.x, p.x), y: min(start.y, p.y),
                           width: abs(p.x - start.x), height: abs(p.y - start.y)).intersection(bounds)
        updateLayers()
        NSCursor.crosshair.set()
    }

    override func mouseUp(with event: NSEvent) {
        guard start != nil else { return }
        start = nil
        onFinish?(selection.width >= 3 && selection.height >= 3 ? selection : nil)
    }

    override func rightMouseDown(with event: NSEvent) { onFinish?(nil) }

    override func keyDown(with event: NSEvent) {
        if Int(event.keyCode) == kVK_Escape { onFinish?(nil) } else { super.keyDown(with: event) }
    }

    override func cancelOperation(_ sender: Any?) { onFinish?(nil) }

    private func updateLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let path = CGMutablePath()
        path.addRect(bounds)
        if !selection.isEmpty { path.addRect(selection) }
        dim.frame = bounds
        dim.path = path
        border.frame = bounds
        border.path = selection.isEmpty ? nil : CGPath(rect: selection.insetBy(dx: 0.5, dy: 0.5), transform: nil)
        CATransaction.commit()

        sizeLabel.isHidden = selection.isEmpty
        guard !selection.isEmpty else { return }
        sizeLabel.stringValue = " \(Int(selection.width)) × \(Int(selection.height)) "
        sizeLabel.sizeToFit()
        let size = sizeLabel.frame.size
        var origin = NSPoint(x: selection.minX, y: selection.minY - size.height - 4)
        if origin.y < bounds.minY + 2 { origin.y = selection.minY + 4 }
        origin.x = min(max(origin.x, bounds.minX + 2), bounds.maxX - size.width - 2)
        sizeLabel.setFrameOrigin(origin)
    }
}

/// Her ekranda dondurulmuş görüntüyü gösterir; seçilen alanı kırpıp döndürür.
final class SelectionOverlay {
    struct Result {
        let image: CGImage
        let pointSize: NSSize
    }

    private var panels: [NSPanel] = []
    private var completion: ((Result?) -> Void)?

    init(shots: [ScreenShot], completion: @escaping (Result?) -> Void) {
        self.completion = completion
        let mouse = NSEvent.mouseLocation
        var keyPanel: (NSPanel, NSView)?
        for shot in shots {
            let frame = shot.screen.frame
            let panel = SelectionPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                       backing: .buffered, defer: false)
            panel.level = NSWindow.Level(257)
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.isOpaque = true
            panel.hasShadow = false
            panel.backgroundColor = .black
            panel.animationBehavior = .none
            panel.acceptsMouseMovedEvents = true
            let view = SelectionView(frame: NSRect(origin: .zero, size: frame.size), image: shot.image)
            view.onFinish = { [weak self] rect in
                self?.finish(rect.flatMap { Self.crop(shot.image, viewSize: frame.size, selection: $0) })
            }
            panel.contentView = view
            panel.setFrame(frame, display: true)
            panel.orderFrontRegardless()
            panels.append(panel)
            if keyPanel == nil || NSMouseInRect(mouse, frame, false) { keyPanel = (panel, view) }
        }
        if let (panel, view) = keyPanel {
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(view)
        }
        NSCursor.crosshair.set()
    }

    private static func crop(_ image: CGImage, viewSize: NSSize, selection: NSRect) -> Result? {
        let sx = CGFloat(image.width) / viewSize.width
        let sy = CGFloat(image.height) / viewSize.height
        let rect = CGRect(x: selection.minX * sx, y: (viewSize.height - selection.maxY) * sy,
                          width: selection.width * sx, height: selection.height * sy).integral
        guard let cropped = image.cropping(to: rect) else { return nil }
        return Result(image: cropped, pointSize: selection.size)
    }

    private func finish(_ result: Result?) {
        guard let completion else { return }
        self.completion = nil
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
        NSCursor.arrow.set()
        completion(result)
    }
}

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
        toolTip = NSLocalizedString("floatingTip", comment: "")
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
    private var hotKeyRefs: [EventHotKeyRef?] = []
    private var capturing = false
    private var overlay: SelectionOverlay?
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
        menu.addItem(NSMenuItem(title: NSLocalizedString("captureText", comment: "") + "  (⌥P)", action: #selector(captureText), keyEquivalent: ""))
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

    // MARK: - Global kısayollar (⌥0: görüntü, ⌥P: metin/OCR)
    // Norveççe klavyede ⌥2/⌥4/⌥7/⌥8/⌥9 sırasıyla @ $ | [ ] yazar; bunlar kullanılmamalı.
    private func registerHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            let me = Unmanaged<AppDelegate>.fromOpaque(userData!).takeUnretainedValue()
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            DispatchQueue.main.async { hk.id == 2 ? me.captureText() : me.capture() }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)

        for (number, key) in [(UInt32(1), kVK_ANSI_0), (UInt32(2), kVK_ANSI_P)] {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: OSType(0x5153_4854), id: number) // 'QSHT'
            let status = RegisterEventHotKey(UInt32(key), UInt32(optionKey), id,
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr { hotKeyRefs.append(ref) } else { NSLog("QuickShot: hotkey kaydedilemedi (\(status))") }
        }
    }

    // MARK: - Yakalama
    @objc func capture() {
        selectArea { [weak self] result in
            guard let result else { return }
            self?.copyImage(result)
        }
    }

    // MARK: - Metin tanıma (OCR)
    @objc func captureText() {
        selectArea { [weak self] result in
            guard let result else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                let text = OCR.recognize(result.image)
                DispatchQueue.main.async { self?.deliver(text) }
            }
        }
    }

    private func copyImage(_ result: SelectionOverlay.Result) {
        let rep = NSBitmapImageRep(cgImage: result.image)
        rep.size = result.pointSize // Retina'da doğru boyutta yapışsın
        guard let png = rep.representation(using: .png, properties: [:]) else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.declareTypes([.png, .tiff], owner: nil)
        pasteboard.setData(png, forType: .png)
        if let tiff = rep.tiffRepresentation { pasteboard.setData(tiff, forType: .tiff) }
        NSSound(contentsOfFile: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif",
                byReference: true)?.play()
    }

    private func deliver(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            Toast.show(NSLocalizedString("ocrNoText", comment: ""))
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func selectArea(completion: @escaping (SelectionOverlay.Result?) -> Void) {
        guard !capturing else { return }
        guard CGPreflightScreenCaptureAccess() else {
            Toast.show(NSLocalizedString("needPermission", comment: ""))
            CGRequestScreenCaptureAccess()
            return
        }
        capturing = true
        Task { @MainActor [weak self] in
            let shots = (try? await ScreenGrabber.grabAllScreens()) ?? []
            guard let self else { return }
            guard !shots.isEmpty else {
                self.capturing = false
                Toast.show(NSLocalizedString("needPermission", comment: ""))
                return
            }
            self.overlay = SelectionOverlay(shots: shots) { [weak self] result in
                self?.overlay = nil
                self?.capturing = false
                completion(result)
            }
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
