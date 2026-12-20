// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "TickerTapeBeta",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "TickerTapeBeta", path: "Sources/TickerTapeBeta")
    ]
)
