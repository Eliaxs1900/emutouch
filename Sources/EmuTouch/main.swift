import AppKit
import Carbon.HIToolbox
import EmuCore

final class OverlayPanel: NSPanel {
    // Siempre puede ser clave: es panel no activante, así que recibe el teclado
    // (para reenviarlo al emulador) sin quitarle el primer plano a la otra app.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var panel: OverlayPanel!
    private var touchView: TouchView!
    private var emulators: [RunningEmulator] = []
    private var current: RunningEmulator?
    private var client: EmulatorInputClient?
    private var statusLine = "Buscando emuladores…"
    private var active = false
    private var calibrating = false
    private var followTimer: Timer?
    private var hotKeyRef: EventHotKeyRef?
    private var lastFocusAttempt = Date.distantPast
    private let defaults = UserDefaults.standard

    private var orientation: Orientation {
        get { Orientation(rawValue: defaults.integer(forKey: key("orientation"))) ?? .portrait }
        set { defaults.set(newValue.rawValue, forKey: key("orientation")) }
    }
    private func key(_ k: String) -> String { "\(current?.avdName ?? "default").\(k)" }

    func applicationDidFinishLaunching(_ n: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "hand.tap", accessibilityDescription: "EmuTouch")
        let menu = NSMenu(); menu.delegate = self
        statusItem.menu = menu

        touchView = TouchView(frame: NSRect(x: 0, y: 0, width: 360, height: 800))
        touchView.showBorder = defaults.object(forKey: "showBorder") as? Bool ?? true
        touchView.showTouches = defaults.object(forKey: "showTouches") as? Bool ?? true
        touchView.focusKeyboard = { [weak self] in self?.focusKeyboard() }
        panel = OverlayPanel(contentRect: NSRect(x: 200, y: 120, width: 360, height: 800),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = touchView
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.delegate = self

        registerHotKey()
        refreshEmulators()
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.refreshEmulators() }

        if defaults.string(forKey: key("frame")) == nil { startCalibration() }
    }

    // MARK: Emuladores

    private func refreshEmulators() {
        emulators = EmulatorDiscovery.list()
        if let c = current, emulators.contains(c) { return }
        select(emulators.first)
    }

    private func select(_ emu: RunningEmulator?) {
        if active { touchView.liftAll() }
        client?.close()
        current = emu
        guard let emu else {
            client = nil; touchView.client = nil
            statusLine = "Sin emuladores con gRPC en ejecución"
            if active { setActive(false) }
            return
        }
        let c = EmulatorInputClient(emulator: emu)
        c.onStatus = { [weak self] s in self?.statusLine = s }
        client = c
        touchView.client = c
        touchView.deviceSize = CGSize(width: emu.displayWidth, height: emu.displayHeight)
        statusLine = "Conectando con \(emu.avdName)…"
        c.ping { [weak self] r in
            DispatchQueue.main.async {
                switch r {
                case .success(let v): self?.statusLine = "✓ \(emu.avdName) · emulador \(v.split(separator: " ").first ?? "")"
                case .failure(let e): self?.statusLine = "✗ \(emu.avdName): \(e)"
                }
            }
        }
        applyOrientation()
        restoreFrame()
    }

    // MARK: Superposición

    private func deviceAspect() -> NSSize {
        guard let e = current else { return NSSize(width: 9, height: 20) }
        return orientation.isLandscape ? NSSize(width: e.displayHeight, height: e.displayWidth)
                                       : NSSize(width: e.displayWidth, height: e.displayHeight)
    }

    private func applyOrientation() {
        touchView.orientation = orientation
        let a = deviceAspect()
        panel.contentAspectRatio = a
        touchView.infoText = "\(current?.avdName ?? "—") · \(Int(a.width))×\(Int(a.height))"
        // Reajusta el recuadro actual a la nueva proporción manteniendo el centro.
        var r = panel.contentRect(forFrameRect: panel.frame)
        let c = CGPoint(x: r.midX, y: r.midY)
        let h = r.height, w = h * a.width / a.height
        r = NSRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)
        panel.setFrame(panel.frameRect(forContentRect: r), display: true)
    }

    private func setStyle(calibrating cal: Bool) {
        let content = panel.contentRect(forFrameRect: panel.frame)
        panel.styleMask = cal ? [.titled, .resizable, .utilityWindow, .nonactivatingPanel, .closable]
                              : [.borderless, .nonactivatingPanel]
        panel.title = "EmuTouch · calibración"
        panel.isMovableByWindowBackground = cal
        panel.contentAspectRatio = deviceAspect()
        panel.setFrame(panel.frameRect(forContentRect: content), display: true)
        touchView.calibrating = cal
    }

    private func startCalibration() {
        if active { touchView.liftAll() }
        active = false
        calibrating = true
        setStyle(calibrating: true)
        panel.orderFrontRegardless()
        panel.makeKey()
        NSApp.activate(ignoringOtherApps: true)
    }

    private func setActive(_ on: Bool) {
        if calibrating { calibrating = false; setStyle(calibrating: false); saveFrame() }
        active = on
        if on {
            setStyle(calibrating: false)
            panel.orderFrontRegardless()
            focusKeyboard()
        } else {
            touchView.liftAll()
            // Antes de ocultar la capa: el foco vuelve a la app de debajo (emulador o
            // Android Studio). Si no, macOS se lo da a Finder.
            let below = appUnderOverlay()
            panel.orderOut(nil)
            if let below { activate(below) } else if NSApp.isActive { NSApp.hide(nil) }
        }
    }

    // MARK: Teclado

    /// App dueña de la ventana normal que hay debajo del centro de la capa.
    private func appUnderOverlay() -> NSRunningApplication? {
        let r = panel.frame
        let screenH = NSScreen.screens.first?.frame.height ?? 0
        let center = CGPoint(x: r.midX, y: screenH - r.midY)   // coordenadas de CGWindow (origen arriba)
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenBelowWindow, .excludeDesktopElements],
                                                    CGWindowID(panel.windowNumber)) as? [[String: Any]] else { return nil }
        let me = ProcessInfo.processInfo.processIdentifier
        for w in list where (w[kCGWindowLayer as String] as? Int) == 0 {
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: b), rect.contains(center) else { continue }
            return NSRunningApplication(processIdentifier: pid)
        }
        return nil
    }

    /// Activación cooperativa (macOS 14+): EmuTouch se activa un instante, cede el
    /// primer plano y la otra app lo toma.
    private func activate(_ app: NSRunningApplication) {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier else { return }
        NSApp.activate()
        NSApp.yieldActivation(to: app)
        app.activate()
    }

    /// Al terminar un toque en la capa: ¿quién recibe el teclado físico?
    /// (Nunca durante el toque: el cambio de app lo cancelaría.)
    private func focusKeyboard() {
        guard active, let emu = current else { return }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == emu.pid { return }
        // La activación es asíncrona: no repetirla mientras está en curso.
        guard Date().timeIntervalSince(lastFocusAttempt) > 1 else { return }
        lastFocusAttempt = Date()
        if let below = appUnderOverlay(), below.processIdentifier == emu.pid {
            // Emulador en ventana independiente: escribe él mismo, igual que sin EmuTouch.
            activate(below)
        } else {
            // Incrustado en Android Studio (u otra ventana): activar Studio podría mandar
            // las teclas al editor, así que la capa recoge el teclado y lo reenvía por gRPC.
            touchView.takeKeyboardFocus()
        }
    }

    private func saveFrame() {
        defaults.set(NSStringFromRect(panel.contentRect(forFrameRect: panel.frame)), forKey: key("frame"))
    }
    private func restoreFrame() {
        if let s = defaults.string(forKey: key("frame")) {
            panel.setFrame(panel.frameRect(forContentRect: NSRectFromString(s)), display: true)
        }
    }

    func windowDidMove(_ n: Notification) { if calibrating { saveFrame() } }
    func windowDidResize(_ n: Notification) { if calibrating { saveFrame() } }
    func windowShouldClose(_ sender: NSWindow) -> Bool { setActive(true); return false }

    /// Encaja la superposición en la ventana del emulador independiente (no incrustado en Android Studio).
    @discardableResult
    private func fitToStandaloneWindow() -> Bool {
        guard let emu = current,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        let wins = list.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == emu.pid && ($0[kCGWindowLayer as String] as? Int) == 0 }
        let rects = wins.compactMap { w -> CGRect? in
            guard let b = w[kCGWindowBounds as String] as? NSDictionary else { return nil }
            return CGRect(dictionaryRepresentation: b)
        }
        guard let best = rects.max(by: { $0.width * $0.height < $1.width * $1.height }), best.width > 50 else { return false }
        let screenH = NSScreen.screens.first?.frame.height ?? 0
        let cocoa = NSRect(x: best.minX, y: screenH - best.maxY, width: best.width, height: best.height)
        let a = deviceAspect()
        var w = cocoa.width, h = w * a.height / a.width
        if h > cocoa.height { h = cocoa.height; w = h * a.width / a.height }
        // El alto que sobra es la barra de título de la ventana (arriba): la pantalla
        // del dispositivo queda pegada al borde inferior, no centrada.
        let r = NSRect(x: cocoa.midX - w / 2, y: cocoa.minY, width: w, height: h)
        if r != panel.contentRect(forFrameRect: panel.frame) {
            panel.setFrame(panel.frameRect(forContentRect: r), display: true)
            saveFrame()
        }
        return true
    }

    // MARK: Atajo global ⌃⌥⌘T

    private func registerHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, ud in
            let me = Unmanaged<AppDelegate>.fromOpaque(ud!).takeUnretainedValue()
            DispatchQueue.main.async { me.toggleActive(nil) }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
        let id = EventHotKeyID(signature: OSType(0x454D5554), id: 1) // 'EMUT'
        RegisterEventHotKey(UInt32(kVK_ANSI_T), UInt32(controlKey | optionKey | cmdKey), id, GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    // MARK: Menú

    func menuNeedsUpdate(_ menu: NSMenu) {
        refreshEmulators()
        menu.removeAllItems()
        let s = NSMenuItem(title: statusLine, action: nil, keyEquivalent: ""); s.isEnabled = false
        menu.addItem(s)
        menu.addItem(.separator())

        let act = NSMenuItem(title: "Activar multitáctil", action: #selector(toggleActive(_:)), keyEquivalent: "t")
        act.keyEquivalentModifierMask = [.control, .option, .command]
        act.state = active ? .on : .off
        act.isEnabled = current != nil
        menu.addItem(act)
        menu.addItem(withTitle: "Calibrar área sobre la pantalla del emulador…", action: #selector(calibrate(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Encajar en la ventana del emulador independiente", action: #selector(fitNow(_:)), keyEquivalent: "")
        let follow = NSMenuItem(title: "Seguir la ventana del emulador independiente", action: #selector(toggleFollow(_:)), keyEquivalent: "")
        follow.state = followTimer != nil ? .on : .off
        menu.addItem(follow)

        let oriItem = NSMenuItem(title: "Orientación del dispositivo", action: nil, keyEquivalent: "")
        let oriMenu = NSMenu()
        for o in Orientation.allCases {
            let it = NSMenuItem(title: o.title, action: #selector(setOrientation(_:)), keyEquivalent: "")
            it.tag = o.rawValue; it.state = o == orientation ? .on : .off
            oriMenu.addItem(it)
        }
        oriItem.submenu = oriMenu
        menu.addItem(oriItem)

        let emuItem = NSMenuItem(title: "Emulador", action: nil, keyEquivalent: "")
        let emuMenu = NSMenu()
        if emulators.isEmpty { emuMenu.addItem(withTitle: "(ninguno en ejecución)", action: nil, keyEquivalent: "") }
        for (i, e) in emulators.enumerated() {
            let it = NSMenuItem(title: "\(e.avdName) — \(e.serial) — \(e.displayWidth)×\(e.displayHeight)", action: #selector(pickEmulator(_:)), keyEquivalent: "")
            it.tag = i; it.state = e == current ? .on : .off
            emuMenu.addItem(it)
        }
        emuItem.submenu = emuMenu
        menu.addItem(emuItem)

        menu.addItem(.separator())
        let border = NSMenuItem(title: "Mostrar borde del área táctil", action: #selector(toggleBorder(_:)), keyEquivalent: "")
        border.state = touchView.showBorder ? .on : .off
        menu.addItem(border)
        let dots = NSMenuItem(title: "Mostrar toques", action: #selector(toggleDots(_:)), keyEquivalent: "")
        dots.state = touchView.showTouches ? .on : .off
        menu.addItem(dots)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Salir de EmuTouch", action: #selector(quit(_:)), keyEquivalent: "q")
        for it in menu.items where it.action != nil { it.target = self }
        for sub in [oriMenu, emuMenu] { for it in sub.items where it.action != nil { it.target = self } }
    }

    @objc func toggleActive(_ s: Any?) { guard current != nil else { return }; setActive(!active) }
    @objc func calibrate(_ s: Any?) { startCalibration() }
    @objc func fitNow(_ s: Any?) {
        if !fitToStandaloneWindow() {
            statusLine = "No se encontró ventana independiente (¿emulador incrustado en Android Studio? Usa Calibrar)"
        }
    }
    @objc func toggleFollow(_ s: Any?) {
        if let t = followTimer { t.invalidate(); followTimer = nil; return }
        followTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            guard let self, !self.calibrating else { return }
            self.fitToStandaloneWindow()
        }
    }
    @objc func setOrientation(_ s: NSMenuItem) {
        orientation = Orientation(rawValue: s.tag) ?? .portrait
        applyOrientation(); saveFrame()
    }
    @objc func pickEmulator(_ s: NSMenuItem) { if emulators.indices.contains(s.tag) { select(emulators[s.tag]) } }
    @objc func toggleBorder(_ s: Any?) { touchView.showBorder.toggle(); defaults.set(touchView.showBorder, forKey: "showBorder") }
    @objc func toggleDots(_ s: Any?) { touchView.showTouches.toggle(); defaults.set(touchView.showTouches, forKey: "showTouches") }
    @objc func quit(_ s: Any?) { touchView.liftAll(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { NSApp.terminate(nil) } }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
