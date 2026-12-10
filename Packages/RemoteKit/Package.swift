// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RemoteKit",
    platforms: [.iOS(.v17), .macOS(.v15)],
    products: [
        // Núcleo sin dependencias: identidad, invitaciones, mensajes firmados y protocolo.
        .library(name: "RemoteKit", targets: ["RemoteKit"]),
        // Transporte: señalización por WebSocket y conexión WebRTC.
        .library(name: "RemoteKitRTC", targets: ["RemoteKitRTC"]),
    ],
    targets: [
        .target(name: "RemoteKit"),
        // Build oficial de stasel/WebRTC M158. Se descarga y verifica con scripts/fetch-webrtc.sh
        // (SwiftPM se colgaba al bajar el binario en esta máquina).
        .binaryTarget(name: "WebRTC", path: "../../Vendor/WebRTC.xcframework"),
        .target(name: "RemoteKitRTC", dependencies: ["RemoteKit", "WebRTC"]),
        .testTarget(name: "RemoteKitTests", dependencies: ["RemoteKit"]),
        // WebRTC en local (siempre) y servidor de enlace real (si MACREMOTE_TEST_SIGNALING está definida).
        .testTarget(name: "RemoteKitRTCTests", dependencies: ["RemoteKit", "RemoteKitRTC"]),
        // De punta a punta contra el agente del Mac en modo de pruebas (scripts/test-all.sh).
        .testTarget(name: "EndToEndTests", dependencies: ["RemoteKit", "RemoteKitRTC"]),
    ],
    swiftLanguageModes: [.v5]
)
