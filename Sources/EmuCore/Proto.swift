import Foundation

/// Codificación protobuf mínima para los mensajes de `emulator_controller.proto`
/// que necesitamos (Touch, TouchEvent, WheelEvent, InputEvent).
public struct TouchPoint: Sendable {
    public var x: Int
    public var y: Int
    public var identifier: Int
    /// 0 = dedo levantado. El emulador espera valores no nulos mientras hay contacto.
    public var pressure: Int
    public var touchMajor: Int

    public init(x: Int, y: Int, identifier: Int, pressure: Int, touchMajor: Int = 0) {
        self.x = x; self.y = y; self.identifier = identifier; self.pressure = pressure; self.touchMajor = touchMajor
    }
}

enum PB {
    static func varint(_ v: UInt64, into d: inout Data) {
        var v = v
        while v >= 0x80 { d.append(UInt8(v & 0x7F) | 0x80); v >>= 7 }
        d.append(UInt8(v))
    }
    static func int32Field(_ field: Int, _ value: Int, into d: inout Data) {
        guard value != 0 else { return }
        varint(UInt64(field << 3), into: &d)
        varint(UInt64(bitPattern: Int64(value)), into: &d)
    }
    static func bytesField(_ field: Int, _ value: Data, into d: inout Data) {
        varint(UInt64(field << 3 | 2), into: &d)
        varint(UInt64(value.count), into: &d)
        d.append(value)
    }

    static func touch(_ t: TouchPoint) -> Data {
        var d = Data()
        int32Field(1, max(0, t.x), into: &d)
        int32Field(2, max(0, t.y), into: &d)
        int32Field(3, max(0, t.identifier), into: &d)
        int32Field(4, max(0, t.pressure), into: &d)
        int32Field(5, max(0, t.touchMajor), into: &d)
        return d
    }

    static func touchEvent(_ touches: [TouchPoint], display: Int = 0) -> Data {
        var d = Data()
        for t in touches { bytesField(1, touch(t), into: &d) }
        int32Field(2, display, into: &d)
        return d
    }

    static func wheelEvent(dx: Int, dy: Int, display: Int = 0) -> Data {
        var d = Data()
        int32Field(1, dx, into: &d)
        int32Field(2, dy, into: &d)
        int32Field(3, display, into: &d)
        return d
    }

    /// KeyboardEvent { codeType = 1, eventType = 2, keyCode = 3, key = 4, text = 5 }
    ///  * codeType 4 = Mac: keyCode es el código virtual de macOS (kVK_*); el emulador
    ///    lo traduce a evdev con las tablas de Chromium.
    ///  * eventType 0 = keydown, 1 = keyup, 2 = keypress (bajar y subir).
    ///  * text: el emulador lo convierte en pulsaciones; no depende de la distribución del teclado.
    static func keyboardEvent(macKeyCode: Int? = nil, eventType: Int, text: String? = nil) -> Data {
        var d = Data()
        if macKeyCode != nil { int32Field(1, 4, into: &d) }
        int32Field(2, eventType, into: &d)
        if let k = macKeyCode { int32Field(3, k, into: &d) }
        if let text, !text.isEmpty { bytesField(4, Data(text.utf8), into: &d) }
        return d
    }

    /// InputEvent { oneof: key_event = 1, touch_event = 2, wheel_event = 6 }
    static func inputEvent(key: Data) -> Data {
        var d = Data(); bytesField(1, key, into: &d); return d
    }
    static func inputEvent(touch: [TouchPoint], display: Int = 0) -> Data {
        var d = Data(); bytesField(2, touchEvent(touch, display: display), into: &d); return d
    }
    static func inputEvent(wheelDx: Int, wheelDy: Int, display: Int = 0) -> Data {
        var d = Data(); bytesField(6, wheelEvent(dx: wheelDx, dy: wheelDy, display: display), into: &d); return d
    }

    /// Prefijo de mensaje gRPC: flag de compresión (0) + longitud big-endian de 4 bytes.
    static func grpcFrame(_ msg: Data) -> Data {
        var d = Data([0])
        var len = UInt32(msg.count).bigEndian
        withUnsafeBytes(of: &len) { d.append(contentsOf: $0) }
        d.append(msg)
        return d
    }
}
