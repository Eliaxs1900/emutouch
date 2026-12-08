import AppKit
import EmuCore

enum Orientation: Int, CaseIterable {
    case portrait = 0, landscape90 = 90, portrait180 = 180, landscape270 = 270

    var title: String {
        switch self {
        case .portrait: return "Vertical (0°)"
        case .landscape90: return "Horizontal (90°, girado a la izquierda)"
        case .portrait180: return "Vertical invertida (180°)"
        case .landscape270: return "Horizontal (270°, girado a la derecha)"
        }
    }
    var isLandscape: Bool { self == .landscape90 || self == .landscape270 }

    /// (u, v) normalizados en la vista (origen arriba-izquierda) -> coordenadas
    /// normalizadas en la orientación natural de la pantalla del dispositivo.
    func toNatural(_ u: CGFloat, _ v: CGFloat) -> (CGFloat, CGFloat) {
        switch self {
        case .portrait: return (u, v)
        case .landscape90: return (1 - v, u)
        case .portrait180: return (1 - u, 1 - v)
        case .landscape270: return (v, 1 - u)
        }
    }
}

/// Vista transparente que captura toques directos (multitáctil real) y ratón/trackpad
/// y los reenvía al emulador por gRPC.
final class TouchView: NSView {
    var client: EmulatorInputClient?
    var deviceSize = CGSize(width: 1080, height: 2400)
    var orientation: Orientation = .portrait
    var calibrating = false { didSet { needsDisplay = true } }
    var showTouches = true
    var showBorder = true { didSet { needsDisplay = true } }
    var infoText = "" { didSet { needsDisplay = true } }

    private var slots: [ObjectIdentifier: (id: Int, obj: NSObject)] = [:]
    private var livePoints: [Int: CGPoint] = [:]
    private var lastDirectTouch = Date.distantPast
    private var mouseDown = false
    private var wheelAccumY: CGFloat = 0
    private var wheelAccumX: CGFloat = 0
    private static let mouseId = 9

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // La capa tapa el emulador y se queda con los clics, así que al tocarla hay que
    // decidir quién recibe el teclado físico (lo hace AppDelegate en `focusKeyboard`):
    //  * emulador en ventana independiente: se le devuelve el foco y escribe él mismo,
    //    igual que sin EmuTouch;
    //  * Android Studio u otra ventana: la capa se hace clave (es un panel no activante)
    //    y reenvía las teclas por gRPC.
    // Los toques (también los del teclado virtual de Android) siguen yendo como toques.
    var focusKeyboard: (() -> Void)?
    override var acceptsFirstResponder: Bool { true }
    private var pressedKeys = Set<UInt16>()

    override init(frame: NSRect) {
        super.init(frame: frame)
        let rec = DirectTouchRecognizer(target: nil, action: nil)
        rec.onTouches = { [weak self] e in self?.handleDirect(e) }
        addGestureRecognizer(rec)
        allowedTouchTypes = [.direct]
        wantsRestingTouches = true
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Mapeo de coordenadas

    private func devicePoint(_ p: CGPoint) -> (Int, Int) {
        let u = min(max(p.x / max(bounds.width, 1), 0), 1)
        let v = min(max(p.y / max(bounds.height, 1), 0), 1)
        let (nx, ny) = orientation.toNatural(u, v)
        let x = Int((nx * deviceSize.width).rounded())
        let y = Int((ny * deviceSize.height).rounded())
        return (min(x, Int(deviceSize.width) - 1), min(y, Int(deviceSize.height) - 1))
    }

    // MARK: Toques directos (pantalla táctil)

    private func slot(for touch: NSTouch) -> Int {
        let obj = touch.identity as! NSObject
        let key = ObjectIdentifier(obj)
        if let s = slots[key] { return s.id }
        let used = Set(slots.values.map(\.id))
        let id = (0..<9).first { !used.contains($0) } ?? 0
        slots[key] = (id, obj)
        return id
    }

    private func release(_ touch: NSTouch) {
        slots.removeValue(forKey: ObjectIdentifier(touch.identity as! NSObject))
    }

    private func handleDirect(_ event: NSEvent) {
        guard !calibrating else { return }
        lastDirectTouch = Date()
        var out: [TouchPoint] = []
        for t in event.touches(matching: .any, in: self) where t.type == .direct {
            let p = t.location(in: self)
            let (x, y) = devicePoint(p)
            let id = slot(for: t)
            switch t.phase {
            case .ended, .cancelled:
                out.append(TouchPoint(x: x, y: y, identifier: id, pressure: 0))
                livePoints[id] = nil
                release(t)
            case .stationary:
                continue
            default:
                out.append(TouchPoint(x: x, y: y, identifier: id, pressure: 512, touchMajor: 8))
                livePoints[id] = p
            }
        }
        client?.sendTouches(out)
        if showTouches { needsDisplay = true }
        // El foco del teclado se pasa cuando se han levantado todos los dedos: cambiar de
        // app con un dedo apoyado cancela el toque y rompe el gesto (p. ej. deslizar a inicio).
        if slots.isEmpty, !out.isEmpty { focusKeyboard?() }
    }

    // MARK: Ratón / trackpad (fallback de un solo puntero)

    private func isSynthesizedFromTouch(_ e: NSEvent) -> Bool {
        e.subtype == .touch || Date().timeIntervalSince(lastDirectTouch) < 0.35 || !slots.isEmpty
    }

    private func sendMouse(_ e: NSEvent, pressure: Int) {
        let p = convert(e.locationInWindow, from: nil)
        let (x, y) = devicePoint(p)
        client?.sendTouches([TouchPoint(x: x, y: y, identifier: Self.mouseId, pressure: pressure, touchMajor: 8)])
        livePoints[Self.mouseId] = pressure > 0 ? p : nil
        if showTouches { needsDisplay = true }
    }

    override func mouseDown(with e: NSEvent) {
        if calibrating { window?.performDrag(with: e); return }
        guard !isSynthesizedFromTouch(e) else { return }
        mouseDown = true
        sendMouse(e, pressure: 512)
    }
    override func mouseDragged(with e: NSEvent) {
        guard !calibrating, mouseDown else { return }
        sendMouse(e, pressure: 512)
    }
    override func mouseUp(with e: NSEvent) {
        guard !calibrating, mouseDown else { return }
        mouseDown = false
        sendMouse(e, pressure: 0)
        focusKeyboard?()
    }

    override func scrollWheel(with e: NSEvent) {
        guard !calibrating else { return }
        // 120 = un "clic" de rueda. Los deltas precisos del trackpad vienen en puntos.
        let scale: CGFloat = e.hasPreciseScrollingDeltas ? 4 : 120
        wheelAccumY += e.scrollingDeltaY * scale
        wheelAccumX += e.scrollingDeltaX * scale
        let dy = Int(wheelAccumY), dx = Int(wheelAccumX)
        guard dx != 0 || dy != 0 else { return }
        wheelAccumY -= CGFloat(dy); wheelAccumX -= CGFloat(dx)
        client?.sendWheel(dx: dx, dy: dy)
    }

    // MARK: Teclado (solo cuando la capa es la ventana clave: modo Android Studio)

    func takeKeyboardFocus() {
        guard let w = window else { return }
        if !w.isKeyWindow { w.makeKey() }
        if w.firstResponder !== self { w.makeFirstResponder(self) }
    }

    /// Texto que se puede mandar tal cual (sin caracteres de control ni teclas de función).
    private static func isPrintable(_ s: String) -> Bool {
        !s.isEmpty && s.unicodeScalars.allSatisfy { u in
            u.value >= 0x20 && u.value != 0x7F && !(0xF700...0xF8FF).contains(u.value)
        }
    }

    override func keyDown(with e: NSEvent) {
        guard !calibrating, let client else { return }
        let mods = e.modifierFlags.intersection([.command, .control])
        if mods == .command {
            // ⌘V pega el portapapeles del Mac en el emulador; el resto de atajos con ⌘ se ignoran.
            if e.charactersIgnoringModifiers?.lowercased() == "v",
               let s = NSPasteboard.general.string(forType: .string) { client.sendText(s) }
            return
        }
        if mods.isEmpty, let s = e.characters, Self.isPrintable(s) {
            client.sendText(s)          // letras, ñ, acentos, símbolos con ⌥…
            return
        }
        // Intro, borrar, tabulador, Esc, flechas… y combinaciones con ⌃ (p. ej. ⌃A).
        client.sendKey(macKeyCode: Int(e.keyCode), down: true)
        pressedKeys.insert(e.keyCode)
    }

    override func keyUp(with e: NSEvent) {
        guard !calibrating, pressedKeys.remove(e.keyCode) != nil else { return }
        client?.sendKey(macKeyCode: Int(e.keyCode), down: false)
    }

    /// Mayúsculas y Control como teclas físicas (para ⇧+flechas o ⌃+letra).
    /// ⌥ y ⌘ no se reenvían: ⌥ ya viene aplicado en el texto (p. ej. ⌥2 = @).
    override func flagsChanged(with e: NSEvent) {
        guard !calibrating else { return }
        let flag: NSEvent.ModifierFlags
        switch e.keyCode {
        case 56, 60: flag = .shift      // kVK_Shift, kVK_RightShift
        case 59, 62: flag = .control    // kVK_Control, kVK_RightControl
        default: return
        }
        let down = e.modifierFlags.contains(flag)
        if down { pressedKeys.insert(e.keyCode) } else { pressedKeys.remove(e.keyCode) }
        client?.sendKey(macKeyCode: Int(e.keyCode), down: down)
    }

    private func releaseKeys() {
        for k in pressedKeys { client?.sendKey(macKeyCode: Int(k), down: false) }
        pressedKeys.removeAll()
    }

    /// Libera cualquier dedo pendiente (al desactivar la superposición).
    func liftAll() {
        releaseKeys()
        let ups = livePoints.map { (id, p) -> TouchPoint in
            let (x, y) = devicePoint(p); return TouchPoint(x: x, y: y, identifier: id, pressure: 0)
        }
        client?.sendTouches(ups)
        livePoints.removeAll(); slots.removeAll(); mouseDown = false
        needsDisplay = true
    }

    // MARK: Dibujo

    override func draw(_ dirtyRect: NSRect) {
        if calibrating {
            NSColor.systemGreen.withAlphaComponent(0.28).setFill()
            bounds.fill()
            NSColor.systemGreen.setStroke()
            let path = NSBezierPath(rect: bounds.insetBy(dx: 1.5, dy: 1.5)); path.lineWidth = 3; path.stroke()
            let style = NSMutableParagraphStyle(); style.alignment = .center
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 15, weight: .semibold),
                .foregroundColor: NSColor.white,
                .paragraphStyle: style,
                .shadow: { let s = NSShadow(); s.shadowBlurRadius = 3; s.shadowColor = .black; return s }(),
            ]
            let text = "Arrastra y redimensiona este recuadro\nhasta cubrir exactamente la pantalla\ndel emulador.\n\n\(infoText)\n\nLuego: menú EmuTouch → Activar multitáctil\n(⌃⌥⌘T)"
            let r = bounds.insetBy(dx: 12, dy: bounds.height * 0.25)
            (text as NSString).draw(in: r, withAttributes: attrs)
            return
        }
        // Relleno casi invisible: imprescindible para que la ventana reciba eventos.
        NSColor(white: 0, alpha: 0.012).setFill()
        bounds.fill()
        if showBorder {
            NSColor.systemBlue.withAlphaComponent(0.55).setStroke()
            let path = NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5)); path.lineWidth = 1; path.stroke()
        }
        if showTouches {
            for (_, p) in livePoints {
                let r = NSRect(x: p.x - 18, y: p.y - 18, width: 36, height: 36)
                NSColor.white.withAlphaComponent(0.35).setFill()
                NSBezierPath(ovalIn: r).fill()
                NSColor.black.withAlphaComponent(0.4).setStroke()
                NSBezierPath(ovalIn: r).stroke()
            }
        }
    }
}
