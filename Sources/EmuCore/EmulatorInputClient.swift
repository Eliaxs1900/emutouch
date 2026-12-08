import Foundation
import Network

/// Cliente gRPC mínimo (HTTP/2 en claro sobre TCP, sin dependencias) para el
/// servicio `android.emulation.control.EmulatorController` del emulador.
///
/// Solo implementa lo necesario:
///  * un stream de larga duración `streamInputEvent` para enviar toques/rueda con latencia mínima,
///  * llamadas unarias (p. ej. `getStatus`) para comprobar conexión y token.
public final class EmulatorInputClient: @unchecked Sendable {
    public let emulator: RunningEmulator
    public var onStatus: ((String) -> Void)?

    private let q = DispatchQueue(label: "emutouch.grpc")
    private var conn: NWConnection?
    private var rx = Data()
    private var nextStreamId: UInt32 = 1

    // Control de flujo de envío (lo que el servidor nos permite mandar).
    private var connSendWindow = 65_535
    private var serverInitialStreamWindow = 65_535
    private var streamSendWindow: [UInt32: Int] = [:]

    // Stream de entrada persistente.
    private var inputStreamId: UInt32?
    private var pending: [(UInt32, Data, Bool)] = []   // (stream, payload, endStream)

    // Llamadas unarias en curso.
    private var unary: [UInt32: (data: Data, done: (Result<Data, Error>) -> Void)] = [:]

    private static let service = "/android.emulation.control.EmulatorController/"

    public struct GRPCError: Error, CustomStringConvertible {
        public let description: String
    }

    public init(emulator: RunningEmulator) {
        self.emulator = emulator
    }

    deinit { conn?.cancel() }

    // MARK: API pública

    public func sendTouches(_ touches: [TouchPoint], display: Int = 0) {
        guard !touches.isEmpty else { return }
        let msg = PB.inputEvent(touch: touches, display: display)
        q.async { self.sendOnInputStream(msg) }
    }

    public func sendWheel(dx: Int, dy: Int, display: Int = 0) {
        guard dx != 0 || dy != 0 else { return }
        let msg = PB.inputEvent(wheelDx: dx, wheelDy: dy, display: display)
        q.async { self.sendOnInputStream(msg) }
    }

    /// Pulsa o suelta una tecla física (código virtual de macOS, kVK_*).
    public func sendKey(macKeyCode: Int, down: Bool) {
        let msg = PB.inputEvent(key: PB.keyboardEvent(macKeyCode: macKeyCode, eventType: down ? 0 : 1))
        q.async { self.sendOnInputStream(msg) }
    }

    /// Escribe texto tal cual, sin depender de la distribución del teclado del Mac.
    /// El emulador solo acepta un carácter por KeyboardEvent (campo `key`), así que
    /// se manda un evento por carácter.
    public func sendText(_ text: String) {
        let msgs = text.map { PB.inputEvent(key: PB.keyboardEvent(eventType: 2, text: String($0))) }
        guard !msgs.isEmpty else { return }
        q.async { for m in msgs { self.sendOnInputStream(m) } }
    }

    /// Versión unaria (`sendKey` del servicio), útil para la CLI: una tecla o un texto, carácter a carácter.
    public func sendKeyUnary(macKeyCode: Int? = nil, text: String? = nil, completion: @escaping (Result<Data, Error>) -> Void) {
        if let text, text.count > 1 {
            var rest = Array(text)
            func next() {
                guard !rest.isEmpty else { completion(.success(Data())); return }
                let c = rest.removeFirst()
                call("sendKey", PB.keyboardEvent(eventType: 2, text: String(c))) { r in
                    if case .failure = r { completion(r) } else { next() }
                }
            }
            next()
            return
        }
        call("sendKey", PB.keyboardEvent(macKeyCode: macKeyCode, eventType: 2, text: text), completion: completion)
    }

    /// Envía un TouchEvent con la llamada unaria `sendTouch` (útil para la CLI).
    public func sendTouchUnary(_ touches: [TouchPoint], completion: @escaping (Result<Data, Error>) -> Void) {
        call("sendTouch", PB.touchEvent(touches), completion: completion)
    }

    /// Comprueba la conexión y el token llamando a `getStatus`.
    public func ping(completion: @escaping (Result<String, Error>) -> Void) {
        call("getStatus", Data()) { r in
            switch r {
            case .success(let d):
                // EmulatorStatus.version es el campo 1 (string).
                var version = "?"
                if d.count > 2, d[d.startIndex] == 0x0A {
                    let len = Int(d[d.startIndex + 1])
                    if d.count >= 2 + len, let s = String(data: d.subdata(in: (d.startIndex + 2)..<(d.startIndex + 2 + len)), encoding: .utf8) { version = s }
                }
                completion(.success(version))
            case .failure(let e): completion(.failure(e))
            }
        }
    }

    public func call(_ method: String, _ message: Data, completion: @escaping (Result<Data, Error>) -> Void) {
        q.async {
            self.ensureConnection()
            let sid = self.openStream(path: Self.service + method)
            self.unary[sid] = (Data(), completion)
            self.enqueue(sid, PB.grpcFrame(message), endStream: true)
        }
    }

    public func close() {
        q.async { self.teardown(reason: nil) }
    }

    // MARK: Conexión

    private func ensureConnection() {
        if conn != nil { return }
        let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(emulator.grpcPort))!, using: .tcp)
        conn = c
        rx.removeAll()
        nextStreamId = 1
        connSendWindow = 65_535
        serverInitialStreamWindow = 65_535
        streamSendWindow.removeAll()
        inputStreamId = nil
        c.stateUpdateHandler = { [weak self] st in
            guard let self else { return }
            switch st {
            case .ready: self.status("Conectado a \(self.emulator.avdName) (gRPC :\(self.emulator.grpcPort))")
            case .failed(let e): self.q.async { self.teardown(reason: "Conexión fallida: \(e)") }
            case .waiting(let e): self.q.async { self.teardown(reason: "Emulador no accesible: \(e)") }
            default: break
            }
        }
        c.start(queue: q)
        // Prefacio HTTP/2 + SETTINGS (sin push, ventana inicial grande) + WINDOW_UPDATE de conexión.
        var out = Data("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n".utf8)
        var settings = Data()
        settings.append(contentsOf: [0x00, 0x02, 0, 0, 0, 0])                 // ENABLE_PUSH = 0
        settings.append(contentsOf: [0x00, 0x04, 0x00, 0xFF, 0xFF, 0xFF])     // INITIAL_WINDOW_SIZE = 16 MiB
        out.append(frame(type: 0x4, flags: 0, stream: 0, payload: settings))
        out.append(frame(type: 0x8, flags: 0, stream: 0, payload: be32(0x3FFF_0000)))
        c.send(content: out, completion: .contentProcessed { _ in })
        receive()
    }

    private func teardown(reason: String?) {
        guard let c = conn else { return }
        conn = nil
        c.stateUpdateHandler = nil
        c.cancel()
        inputStreamId = nil
        pending.removeAll()
        let err = GRPCError(description: reason ?? "cerrado")
        let calls = unary; unary.removeAll()
        for (_, u) in calls { u.done(.failure(err)) }
        if let reason { status(reason) }
    }

    private func status(_ s: String) {
        let cb = onStatus
        DispatchQueue.main.async { cb?(s) }
    }

    // MARK: Streams

    private func openStream(path: String) -> UInt32 {
        let sid = nextStreamId
        nextStreamId += 2
        var h = Data()
        func lit(_ n: String, _ v: String) { hpackLiteral(n, v, into: &h) }
        lit(":method", "POST")
        lit(":scheme", "http")
        lit(":path", path)
        lit(":authority", "127.0.0.1:\(emulator.grpcPort)")
        lit("content-type", "application/grpc")
        lit("te", "trailers")
        lit("user-agent", "emutouch/1.0")
        if let t = emulator.grpcToken { lit("authorization", "Bearer \(t)") }
        streamSendWindow[sid] = serverInitialStreamWindow
        conn?.send(content: frame(type: 0x1, flags: 0x4, stream: sid, payload: h), completion: .contentProcessed { _ in })
        return sid
    }

    private func sendOnInputStream(_ msg: Data) {
        ensureConnection()
        if inputStreamId == nil { inputStreamId = openStream(path: Self.service + "streamInputEvent") }
        enqueue(inputStreamId!, PB.grpcFrame(msg), endStream: false)
    }

    private func enqueue(_ sid: UInt32, _ payload: Data, endStream: Bool) {
        pending.append((sid, payload, endStream))
        flush()
    }

    private func flush() {
        guard let c = conn else { return }
        var out = Data()
        while let (sid, payload, end) = pending.first {
            let sw = streamSendWindow[sid] ?? 0
            guard payload.count <= connSendWindow, payload.count <= sw else { break }
            pending.removeFirst()
            connSendWindow -= payload.count
            streamSendWindow[sid] = sw - payload.count
            out.append(frame(type: 0x0, flags: end ? 0x1 : 0, stream: sid, payload: payload))
        }
        if !out.isEmpty { c.send(content: out, completion: .contentProcessed { _ in }) }
    }

    // MARK: Recepción

    private func receive() {
        conn?.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data { self.rx.append(data); self.parseFrames() }
            if isComplete || error != nil {
                self.teardown(reason: error.map { "Conexión cerrada: \($0)" } ?? "El emulador cerró la conexión")
                return
            }
            self.receive()
        }
    }

    private func parseFrames() {
        while rx.count >= 9 {
            let b = [UInt8](rx.prefix(9))
            let len = Int(b[0]) << 16 | Int(b[1]) << 8 | Int(b[2])
            guard rx.count >= 9 + len else { return }
            let type = b[3], flags = b[4]
            let sid = (UInt32(b[5]) << 24 | UInt32(b[6]) << 16 | UInt32(b[7]) << 8 | UInt32(b[8])) & 0x7FFF_FFFF
            let payload = rx.subdata(in: (rx.startIndex + 9)..<(rx.startIndex + 9 + len))
            rx.removeSubrange(rx.startIndex..<(rx.startIndex + 9 + len))
            handle(type: type, flags: flags, sid: sid, payload: payload)
        }
    }

    private func handle(type: UInt8, flags: UInt8, sid: UInt32, payload: Data) {
        let p = [UInt8](payload)
        switch type {
        case 0x0: // DATA
            if !p.isEmpty {
                // Devolvemos crédito para no agotar nunca la ventana de recepción.
                var wu = frame(type: 0x8, flags: 0, stream: 0, payload: be32(UInt32(p.count)))
                if flags & 0x1 == 0 { wu.append(frame(type: 0x8, flags: 0, stream: sid, payload: be32(UInt32(p.count)))) }
                conn?.send(content: wu, completion: .contentProcessed { _ in })
            }
            unary[sid]?.data.append(payload)
            if flags & 0x1 != 0 { finishStream(sid, trailers: nil) }
        case 0x1, 0x9: // HEADERS / CONTINUATION
            if flags & 0x1 != 0 { finishStream(sid, trailers: payload) }
        case 0x3: // RST_STREAM
            let code = p.count >= 4 ? UInt32(p[0]) << 24 | UInt32(p[1]) << 16 | UInt32(p[2]) << 8 | UInt32(p[3]) : 0
            failStream(sid, GRPCError(description: "RST_STREAM código \(code)"))
        case 0x4: // SETTINGS
            if flags & 0x1 == 0 {
                var i = 0
                while i + 6 <= p.count {
                    let id = Int(p[i]) << 8 | Int(p[i + 1])
                    let v = Int(p[i + 2]) << 24 | Int(p[i + 3]) << 16 | Int(p[i + 4]) << 8 | Int(p[i + 5])
                    if id == 0x4 {
                        let delta = v - serverInitialStreamWindow
                        serverInitialStreamWindow = v
                        for k in streamSendWindow.keys { streamSendWindow[k]! += delta }
                    }
                    i += 6
                }
                conn?.send(content: frame(type: 0x4, flags: 0x1, stream: 0, payload: Data()), completion: .contentProcessed { _ in })
                flush()
            }
        case 0x6: // PING
            if flags & 0x1 == 0 { conn?.send(content: frame(type: 0x6, flags: 0x1, stream: 0, payload: payload), completion: .contentProcessed { _ in }) }
        case 0x7: // GOAWAY
            teardown(reason: "El emulador cerró la sesión gRPC (GOAWAY)")
        case 0x8: // WINDOW_UPDATE
            guard p.count >= 4 else { return }
            let inc = Int((UInt32(p[0]) << 24 | UInt32(p[1]) << 16 | UInt32(p[2]) << 8 | UInt32(p[3])) & 0x7FFF_FFFF)
            if sid == 0 { connSendWindow += inc } else if streamSendWindow[sid] != nil { streamSendWindow[sid]! += inc }
            flush()
        default: break
        }
    }

    private func finishStream(_ sid: UInt32, trailers: Data?) {
        streamSendWindow[sid] = nil
        if let u = unary.removeValue(forKey: sid) {
            if let msg = Self.firstGrpcMessage(u.data) { u.done(.success(msg)) }
            else { u.done(.failure(GRPCError(description: "respuesta vacía (¿token gRPC inválido o método no permitido?)"))) }
        }
        if sid == inputStreamId {
            inputStreamId = nil
            pending.removeAll { $0.0 == sid }
            status("El emulador cerró el stream de entrada; se reabrirá con el siguiente toque")
        }
    }

    private func failStream(_ sid: UInt32, _ e: Error) {
        streamSendWindow[sid] = nil
        unary.removeValue(forKey: sid)?.done(.failure(e))
        if sid == inputStreamId { inputStreamId = nil; pending.removeAll { $0.0 == sid }; status("Stream de entrada reiniciado: \(e)") }
    }

    private static func firstGrpcMessage(_ d: Data) -> Data? {
        guard d.count >= 5 else { return nil }
        let b = [UInt8](d)
        let len = Int(b[1]) << 24 | Int(b[2]) << 16 | Int(b[3]) << 8 | Int(b[4])
        guard b.count >= 5 + len else { return nil }
        return Data(b[5..<(5 + len)])
    }

    // MARK: Utilidades HTTP/2

    private func frame(type: UInt8, flags: UInt8, stream: UInt32, payload: Data) -> Data {
        var d = Data([UInt8((payload.count >> 16) & 0xFF), UInt8((payload.count >> 8) & 0xFF), UInt8(payload.count & 0xFF), type, flags])
        d.append(be32(stream & 0x7FFF_FFFF))
        d.append(payload)
        return d
    }

    private func be32(_ v: UInt32) -> Data {
        Data([UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)])
    }

    /// HPACK "Literal Header Field without Indexing — New Name", sin Huffman.
    private func hpackLiteral(_ name: String, _ value: String, into d: inout Data) {
        d.append(0x00)
        hpackString(name, into: &d)
        hpackString(value, into: &d)
    }

    private func hpackString(_ s: String, into d: inout Data) {
        let bytes = Array(s.utf8)
        hpackInt(bytes.count, prefixBits: 7, into: &d)
        d.append(contentsOf: bytes)
    }

    private func hpackInt(_ v: Int, prefixBits: Int, into d: inout Data) {
        let maxPrefix = (1 << prefixBits) - 1
        if v < maxPrefix { d.append(UInt8(v)); return }
        d.append(UInt8(maxPrefix))
        var r = v - maxPrefix
        while r >= 128 { d.append(UInt8(r % 128 + 128)); r /= 128 }
        d.append(UInt8(r))
    }
}
