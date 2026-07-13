// swift-tools-version: 5.9
import PackageDescription
import Foundation

// EdgeMind is structured as a Swift Package so the domain/data/inference
// logic is fully unit-testable off-device. The SwiftUI app target in Xcode
// depends on this package; `swift test` runs the pure-logic suites on macOS.
//
// llama.cpp backend (opt-in):
//   The real llama.cpp adapter (LlamaCppTokenStreamer) compiles only when the
//   `llama` module is linkable. To enable it:
//     1. Build llama.cpp's xcframework:  ./build-xcframework.sh   (in llama.cpp)
//     2. Copy the result to  Frameworks/llama.xcframework  (or set
//        EDGEMIND_LLAMA_XCFRAMEWORK to its path).
//     3. Build with the flag set:  EDGEMIND_LLAMA=1 swift build
//        (In Xcode, add the xcframework to the app target and set the
//         EDGEMIND_LLAMA build setting / -D flag as described in the README.)
//   Without the flag the package builds exactly as before and llama.cpp is
//   reported unsupported, so nothing fakes output.

let env = ProcessInfo.processInfo.environment
let llamaEnabled = env["EDGEMIND_LLAMA"] != nil
let llamaXCFrameworkPath = env["EDGEMIND_LLAMA_XCFRAMEWORK"] ?? "Frameworks/llama.xcframework"

var targets: [Target] = [
    .target(
        name: "EdgeMind",
        dependencies: llamaEnabled ? ["llama"] : [],
        path: "Sources/EdgeMind",
        resources: [.process("Resources/catalog.json")],
        swiftSettings: llamaEnabled ? [.define("EDGEMIND_LLAMA")] : []
    ),
    .testTarget(
        name: "EdgeMindTests",
        dependencies: ["EdgeMind"],
        path: "Tests/EdgeMindTests"
    )
]

if llamaEnabled {
    // Prebuilt Metal-accelerated llama.cpp, exposing the `llama` C module.
    targets.append(.binaryTarget(name: "llama", path: llamaXCFrameworkPath))
}

let package = Package(
    name: "EdgeMind",
    platforms: [
        .iOS(.v16),
        .macOS(.v13) // macOS support is test-only (pure logic runs on the host).
    ],
    products: [
        .library(name: "EdgeMind", targets: ["EdgeMind"])
    ],
    targets: targets
)
