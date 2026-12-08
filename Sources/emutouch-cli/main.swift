import EmuCore
import Foundation

// CLI de pruebas: valida el puente gRPC sin necesidad de pantalla táctil.
//   emutouch-cli list
//   emutouch-cli ping
//   emutouch-cli tap X Y
//   emutouch-cli swipe X1 Y1 X2 Y2 [ms]
//   emutouch-cli pinch CX CY R_INICIO R_FIN [ms]     (dos dedos simultáneos)
//   emutouch-cli text "hola ñ"                         (escribe texto)
//   emutouch-cli key 51                                (tecla por código de macOS, 51 = borrar)

let args = Array(CommandLine.arguments.dropFirst())
let emus = EmulatorDiscovery.list()

func die(_ s: String) -> Never { FileHandle.standardError.write(Data((s + "\n").utf8)); exit(1) }

guard let cmd = args.first else {
    die("uso: emutouch-cli list | ping | tap X Y | swipe X1 Y1 X2 Y2 [ms] | pinch CX CY R0 R1 [ms] | text TEXTO | key CODIGO")
}

if cmd == "list" {
    if emus.isEmpty { print("No hay emuladores en ejecución con gRPC.") }
    for e in emus {
        print("\(e.serial)\t\(e.avdName)\tgRPC:\(e.grpcPort)\ttoken:\(e.grpcToken == nil ? "no" : "sí")\t\(e.displayWidth)x\(e.displayHeight)")
    }
    exit(0)
}

guard let emu = emus.first else { die("No hay emuladores en ejecución con gRPC.") }
let client = EmulatorInputClient(emulator: emu)
let nums = args.dropFirst().compactMap { Double($0) }

func run(_ steps: [[TouchPoint]], intervalMs: Double) {
    for s in steps {
        client.sendTouches(s)
        Thread.sleep(forTimeInterval: intervalMs / 1000)
    }
    // Comprobación final: una llamada unaria confirma que la sesión siguió viva.
    let sem = DispatchSemaphore(value: 0)
    client.ping { r in
        switch r {
        case .success(let v): print("OK (emulador \(v))")
        case .failure(let e): print("ERROR: \(e)")
        }
        sem.signal()
    }
    _ = sem.wait(timeout: .now() + 5)
}

switch cmd {
case "ping":
    let sem = DispatchSemaphore(value: 0)
    client.ping { r in
        switch r {
        case .success(let v): print("Conectado a \(emu.avdName), versión \(v)")
        case .failure(let e): print("ERROR: \(e)")
        }
        sem.signal()
    }
    if sem.wait(timeout: .now() + 5) == .timedOut { die("timeout") }

case "text" where args.count >= 2, "key" where nums.count >= 1:
    let sem = DispatchSemaphore(value: 0)
    let done: (Result<Data, Error>) -> Void = { r in
        if case .failure(let e) = r { print("ERROR: \(e)") } else { print("OK") }
        sem.signal()
    }
    if cmd == "text" { client.sendKeyUnary(text: args.dropFirst().joined(separator: " "), completion: done) }
    else { client.sendKeyUnary(macKeyCode: Int(nums[0]), completion: done) }
    if sem.wait(timeout: .now() + 5) == .timedOut { die("timeout") }

case "tap" where nums.count >= 2:
    let (x, y) = (Int(nums[0]), Int(nums[1]))
    run([[TouchPoint(x: x, y: y, identifier: 0, pressure: 512)],
         [TouchPoint(x: x, y: y, identifier: 0, pressure: 0)]], intervalMs: 60)

case "swipe" where nums.count >= 4:
    let ms = nums.count > 4 ? nums[4] : 300
    let n = 20
    var steps: [[TouchPoint]] = []
    for i in 0...n {
        let t = Double(i) / Double(n)
        steps.append([TouchPoint(x: Int(nums[0] + (nums[2] - nums[0]) * t), y: Int(nums[1] + (nums[3] - nums[1]) * t), identifier: 0, pressure: 512)])
    }
    steps.append([TouchPoint(x: Int(nums[2]), y: Int(nums[3]), identifier: 0, pressure: 0)])
    run(steps, intervalMs: ms / Double(n))

case "pinch" where nums.count >= 4:
    let (cx, cy, r0, r1) = (nums[0], nums[1], nums[2], nums[3])
    let ms = nums.count > 4 ? nums[4] : 400
    let n = 20
    var steps: [[TouchPoint]] = []
    var last: (Int, Int, Int, Int) = (0, 0, 0, 0)
    for i in 0...n {
        let r = r0 + (r1 - r0) * Double(i) / Double(n)
        last = (Int(cx - r), Int(cy - r), Int(cx + r), Int(cy + r))
        steps.append([TouchPoint(x: last.0, y: last.1, identifier: 0, pressure: 512),
                      TouchPoint(x: last.2, y: last.3, identifier: 1, pressure: 512)])
    }
    steps.append([TouchPoint(x: last.0, y: last.1, identifier: 0, pressure: 0),
                  TouchPoint(x: last.2, y: last.3, identifier: 1, pressure: 0)])
    run(steps, intervalMs: ms / Double(n))

default:
    die("argumentos no válidos")
}
