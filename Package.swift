// swift-tools-version: 6.2
import PackageDescription
import Foundation

// Frazia — dictation for macOS: press a hotkey, speak, text appears at the caret.
// Pre-release multi-model branch (macOS 15+, Apple Silicon):
// - Whisper local inference via static libs from Vendor/whisper.cpp
// - Qwen3-ASR & Qwen 3.5 local inference natively via MLX Swift (mlx-audio-swift + mlx-swift-lm)
// - Gemma 4 E2B/E4B native Audio-LLM via bundled frazia-llama-server built from Vendor/llama.cpp

let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let whisperBuildCandidates = [
    packageRoot.appendingPathComponent("Vendor/whisper.cpp/build-macos15"),
    packageRoot.appendingPathComponent("Vendor/whisper.cpp/build-macos13"),
]
let whisperBuildDir = whisperBuildCandidates.first {
    FileManager.default.fileExists(atPath: $0.path)
} ?? whisperBuildCandidates[0]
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
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.9.6"),
        .package(url: "https://github.com/ml-explore/mlx-swift.git", .upToNextMinor(from: "0.33.0")),
        .package(
            url: "https://github.com/ml-explore/mlx-swift-lm.git",
            exact: "3.33.0",
            traits: []
        ),
        .package(
            url: "https://github.com/Blaizzy/mlx-audio-swift.git",
            revision: "096fd9f732cfdbddda102e38eed2f544c0e426fd"
        ),
        .package(url: "https://github.com/huggingface/swift-transformers.git", .upToNextMajor(from: "1.1.6")),
        .package(url: "https://github.com/huggingface/swift-huggingface.git", .upToNextMajor(from: "0.8.1")),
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
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXLLM", package: "mlx-swift-lm"),
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
                .product(name: "MLXAudioCore", package: "mlx-audio-swift"),
                .product(name: "MLXAudioSTT", package: "mlx-audio-swift"),
                .product(name: "Tokenizers", package: "swift-transformers"),
                .product(name: "HuggingFace", package: "swift-huggingface"),
            ],
            path: "Sources/Frazia",
            resources: [
                .copy("Resources/SpeechDetection"),
                .process("Resources/Localizable.xcstrings"),
                .process("Resources/InfoPlist.xcstrings"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v5),
                .define("FRAZIA_DEV_BENCHMARK", .when(configuration: .debug)),
                // whisper.h includes <ggml.h>, which lives in the vendored tree.
                .unsafeFlags(["-Xcc", "-I\(ggmlIncludeDir)"]),
            ],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
            ]
        ),
        .testTarget(
            name: "FraziaTests",
            dependencies: ["Frazia"],
            swiftSettings: [
                .swiftLanguageMode(.v5),
                .define("FRAZIA_DEV_BENCHMARK", .when(configuration: .debug)),
            ]
        ),
    ],
    cxxLanguageStandard: .gnucxx14
)
