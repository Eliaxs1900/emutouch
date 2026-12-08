import Foundation

/// Un emulador en ejecución descubierto a partir de los ficheros
/// `~/Library/Caches/TemporaryItems/avd/running/pid_<pid>.ini` que el propio
/// emulador escribe para sus clientes (Android Studio usa la misma vía).
public struct RunningEmulator: Equatable, Sendable {
    public let pid: Int32
    public let avdName: String
    public let grpcPort: Int
    public let grpcToken: String?
    public let avdDir: String?
    public let consolePort: Int?
    public let displayWidth: Int
    public let displayHeight: Int

    public var serial: String { consolePort.map { "emulator-\($0)" } ?? "pid \(pid)" }
}

public enum EmulatorDiscovery {
    static var runningDirs: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var dirs = [home.appendingPathComponent("Library/Caches/TemporaryItems/avd/running")]
        if let tmp = ProcessInfo.processInfo.environment["ANDROID_EMULATOR_HOME"] {
            dirs.append(URL(fileURLWithPath: tmp).appendingPathComponent("avd/running"))
        }
        return dirs
    }

    static func parseIni(_ url: URL) -> [String: String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var out: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let k = line[..<eq].trimmingCharacters(in: .whitespaces)
            let v = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            out[k] = v
        }
        return out
    }

    public static func list() -> [RunningEmulator] {
        var result: [RunningEmulator] = []
        for dir in runningDirs {
            guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for f in files where f.lastPathComponent.hasPrefix("pid_") && f.pathExtension == "ini" {
                let pidStr = f.deletingPathExtension().lastPathComponent.dropFirst(4)
                guard let pid = Int32(pidStr), kill(pid, 0) == 0 else { continue }
                let ini = parseIni(f)
                guard let portStr = ini["grpc.port"], let port = Int(portStr) else { continue }
                var w = 1080, h = 2400
                if let avdDir = ini["avd.dir"] {
                    let cfg = parseIni(URL(fileURLWithPath: avdDir).appendingPathComponent("config.ini"))
                    if let cw = cfg["hw.lcd.width"].flatMap(Int.init), let ch = cfg["hw.lcd.height"].flatMap(Int.init) {
                        w = cw; h = ch
                    }
                }
                result.append(RunningEmulator(
                    pid: pid,
                    avdName: ini["avd.name"] ?? ini["avd.id"] ?? "Emulador",
                    grpcPort: port,
                    grpcToken: ini["grpc.token"],
                    avdDir: ini["avd.dir"],
                    consolePort: ini["port.serial"].flatMap(Int.init),
                    displayWidth: w,
                    displayHeight: h))
            }
        }
        return result.sorted { $0.pid < $1.pid }
    }
}
