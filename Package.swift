// swift-tools-version: 6.2
import Foundation
import PackageDescription

/// Without the SDK named to the linker's own clang, the binary says it was built with the minimum
/// (14.0), and macOS then draws it with its controls from before 26. Asked of `xcrun`, so it follows
/// the installed SDK.
let stamp: [LinkerSetting] = {
    let xcrun = Process(), out = Pipe()
    xcrun.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    xcrun.arguments = ["--sdk", "macosx", "--show-sdk-path"]
    xcrun.standardOutput = out
    guard (try? xcrun.run()) != nil else { return [] }
    let path = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    xcrun.waitUntilExit()
    guard xcrun.terminationStatus == 0, !path.isEmpty else { return [] }
    return [.unsafeFlags(["-Xclang-linker", "-isysroot", "-Xclang-linker", path])]
}()

let package = Package(
    name: "Oro",
    platforms: [.macOS(.v14)],
    dependencies: [
        // v0.18.8. No traits: Oro uses no text-to-speech, speaker diarization or number normalising.
        .package(url: "https://github.com/FluidInference/FluidAudio.git",
                 revision: "7e73ea3099706a21cf06e478c4440d1e9cdd0830", traits: [])
    ],
    targets: [
        .target(name: "OroObjC"),
        // Pure logic: Foundation and Accelerate only.
        .target(name: "OroCore", swiftSettings: [.swiftLanguageMode(.v6)]),
        // The microphone. No FluidAudio: logging, levels and samples leave through closures.
        .target(name: "OroMac", dependencies: ["OroObjC", "OroCore"], swiftSettings: [.swiftLanguageMode(.v6)]),
        .binaryTarget(
            name: "CTinyASR",
            url: "https://github.com/quantipixels/oro/releases/download/tinyasr-c2e03f2/CTinyASR.xcframework.zip",
            checksum: "ce634e12f5bdecee4a633e178240878dbf4bf5117e71bbfbd07dc80ff58180e6"
        ),
        // Recorded audio to written text. The only target that imports FluidAudio and CTinyASR.
        .target(
            name: "OroSpeech",
            dependencies: ["OroCore", "CTinyASR", .product(name: "FluidAudio", package: "FluidAudio")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .executableTarget(
            name: "Oro",
            dependencies: ["OroCore", "OroMac", "OroSpeech"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: stamp
        ),
        .testTarget(
            name: "OroTests",
            dependencies: ["Oro", "OroCore", "OroMac", "OroObjC", "OroSpeech",
                           .product(name: "FluidAudio", package: "FluidAudio")],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: stamp
        )
    ]
)
