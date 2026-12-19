// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Nephlim",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "NephlimApp", targets: ["NephlimApp"])
    ],
    targets: [
        .executableTarget(
            name: "NephlimApp",
            path: "Sources/NephlimApp",
            // Bridge.swift/Desktop.swift remain canonical at the repo root
            // (generate.py / swiftc typecheck) and are symlinked in here,
            // because SwiftPM ignores sources outside the target path.
            sources: [
                "App.swift",
                "AppState.swift",
                "Bridge.swift",
                "Desktop.swift",
                "TargetInspector.swift",
                "Views.swift",
                "WorkerClient.swift"
            ],
            linkerSettings: [
                .linkedFramework("SwiftUI"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Speech"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices")
            ]
        )
    ]
)
