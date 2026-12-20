// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "IrodoriTTS",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "IrodoriTTS", targets: ["IrodoriTTS"]),
        .library(name: "IrodoriTTSV5", targets: ["IrodoriTTSV5"]),
        .executable(name: "irodori", targets: ["IrodoriCLI"]),
    ],
    targets: [
        .target(name: "IrodoriNative", publicHeadersPath: "include",
                cxxSettings: [.define("IRODORI_COREML_ONLY", to: "1")],
                linkerSettings: [.linkedFramework("Foundation"), .linkedFramework("CoreML"),
                                 .linkedFramework("Accelerate")]),
        .target(name: "IrodoriModelFiles"),
        .target(name: "IrodoriTTS", dependencies: ["IrodoriNative", "IrodoriModelFiles"],
                linkerSettings: [.linkedFramework("AVFoundation")]),
        .target(name: "IrodoriTTSV5", dependencies: ["IrodoriModelFiles"],
                resources: [.copy("PrivacyInfo.xcprivacy"), .copy("DecoderFiles.json")],
                linkerSettings: [.linkedFramework("Accelerate"), .linkedFramework("AVFoundation"),
                                 .linkedFramework("CoreML")]),
        .executableTarget(name: "IrodoriCLI", dependencies: ["IrodoriTTS"]),
        .testTarget(name: "IrodoriTTSTests", dependencies: ["IrodoriTTS"]),
        .testTarget(name: "IrodoriTTSV5Tests", dependencies: ["IrodoriTTSV5"]),
    ],
    cxxLanguageStandard: .cxx17
)
