// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "EmuTouch",
    platforms: [.macOS(.v14)],
    targets: [
        // Núcleo sin dependencias: descubrimiento de emuladores, cliente gRPC/HTTP2 mínimo y protobuf.
        .target(
            name: "EmuCore",
            path: "Sources/EmuCore",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.linkedFramework("Network")]
        ),
        // App de barra de menús con la superposición táctil.
        .executableTarget(
            name: "EmuTouch",
            dependencies: ["EmuCore"],
            path: "Sources/EmuTouch",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("Carbon")]
        ),
        // CLI de pruebas (tap / swipe / pinch) para validar el puente sin pantalla táctil.
        .executableTarget(
            name: "emutouch-cli",
            dependencies: ["EmuCore"],
            path: "Sources/emutouch-cli",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
