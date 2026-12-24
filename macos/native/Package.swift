// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "DockTickerTapeNative",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "DockTickerTapeNative", path: "Sources/TickerTapeBeta")
    ]
)
