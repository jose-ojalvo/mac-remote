// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RemoteKit",
    platforms: [.iOS(.v17), .macOS(.v15)],
    products: [
        // Dependency-free core: identity, invites, signed messages and protocol.
        .library(name: "RemoteKit", targets: ["RemoteKit"]),
        // Transport: WebSocket signaling and the WebRTC connection.
        .library(name: "RemoteKitRTC", targets: ["RemoteKitRTC"]),
    ],
    targets: [
        .target(name: "RemoteKit"),
        // Official stasel/WebRTC M158 build. Downloaded and verified by scripts/fetch-webrtc.sh
        // (SwiftPM hung while fetching the binary on this machine).
        .binaryTarget(name: "WebRTC", path: "../../Vendor/WebRTC.xcframework"),
        .target(name: "RemoteKitRTC", dependencies: ["RemoteKit", "WebRTC"]),
        .testTarget(name: "RemoteKitTests", dependencies: ["RemoteKit"]),
        // WebRTC locally (always) and against the real signaling server (if MACREMOTE_TEST_SIGNALING is set).
        .testTarget(name: "RemoteKitRTCTests", dependencies: ["RemoteKit", "RemoteKitRTC"]),
        // End to end against the Mac agent in test mode (scripts/test-all.sh).
        .testTarget(name: "EndToEndTests", dependencies: ["RemoteKit", "RemoteKitRTC"]),
    ],
    swiftLanguageModes: [.v5]
)
