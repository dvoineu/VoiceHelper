// swift-tools-version:5.9
import PackageDescription
import Foundation

// Frazia — dictation for macOS: press a hotkey, speak, text appears at the caret.
// Local inference ships as static libs built from Vendor/whisper.cpp (see build.sh).

let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let whisperBuildDir = packageRoot.appendingPathComponent("Vendor/whisper.cpp/build-macos13")
let ggmlIncludeDir = packageRoot.appendingPathComponent("Vendor/whisper.cpp/ggml/include").path

func whisperStaticLibs() -> [URL] {
    guard let en = FileManager.default.enumerator(
        at: whisperBuildDir,
        includingPropertiesForKeys: nil,
        options: [.skipsHiddenFiles]
    ) else { return [] }
    var libs: [URL] = []
    for case let url as URL in en where url.pathExtension == "a" {
        let required = ["libwhisper.a", "libggml.a", "libggml-base.a", "libggml-cpu.a", "libggml-metal.a"]
        if required.contains(url.lastPathComponent) { libs.append(url) }
    }
    // force_load everything: ggml splits into several archives (base/cpu/metal/whisper)
    // and their link order varies between ggml versions.
    return libs.sorted { $0.path < $1.path }
}

var whisperLinkerSettings: [LinkerSetting] = [
    .linkedFramework("Accelerate"),
    .linkedFramework("Metal"),
    .linkedFramework("Foundation"),
    .linkedLibrary("c++"),
]

let libs = whisperStaticLibs()
if libs.isEmpty {
    print("warning: no static libs under Vendor/whisper.cpp/build — run ./build.sh first")
}
for lib in libs {
    whisperLinkerSettings.append(.unsafeFlags(["-Xlinker", "-force_load", "-Xlinker", lib.path]))
}

let package = Package(
    name: "Frazia",
    defaultLocalization: "en",
    platforms: [.macOS(.v13)],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.9.6"),
    ],
    targets: [
        .target(
            name: "CWhisper",
            path: "Sources/CWhisper",
            publicHeadersPath: "include",
            cSettings: [
                .unsafeFlags(["-I\(ggmlIncludeDir)"]),
            ],
            linkerSettings: whisperLinkerSettings
        ),
        .executableTarget(
            name: "Frazia",
            dependencies: [
                "CWhisper",
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            path: "Sources/Frazia",
            resources: [
                .copy("Resources/SpeechDetection"),
                .process("Resources/Localizable.xcstrings"),
                .process("Resources/InfoPlist.xcstrings"),
            ],
            swiftSettings: [
                // whisper.h includes <ggml.h>, which lives in the vendored tree.
                .unsafeFlags(["-Xcc", "-I\(ggmlIncludeDir)"]),
            ],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
            ]
        ),
        .testTarget(name: "FraziaTests", dependencies: ["Frazia"]),
    ],
    cxxLanguageStandard: .gnucxx14
)
