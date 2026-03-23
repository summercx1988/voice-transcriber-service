// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "VoiceTranscriberService",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "voice-transcriber-service", targets: ["VoiceTranscriberService"])
    ],
    targets: [
        .executableTarget(
            name: "VoiceTranscriberService",
            path: "Sources",
            swiftSettings: [
                .unsafeFlags(["-parse-as-library"])
            ]
        )
    ]
)
