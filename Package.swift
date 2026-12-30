// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SwiftTor",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "Bencode", targets: ["Bencode"]),
        .library(name: "TorrentCore", targets: ["TorrentCore"]),
        .library(name: "TorrentNetwork", targets: ["TorrentNetwork"]),
        .library(name: "TorrentEngine", targets: ["TorrentEngine"]),
        .library(name: "SwiftTorUI", targets: ["SwiftTorUI"]),
        .executable(name: "SwiftTorAppKit", targets: ["SwiftTorAppKit"]),
        .executable(name: "swifttor-cli", targets: ["SwiftTorCLI"])
    ],
    targets: [
        // Pure zero-dependency Bencode codec with raw `info` slice preservation
        .target(
            name: "Bencode",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),

        // Core BitTorrent domain models, wire protocol framing, piece picker, rate limiter
        .target(
            name: "TorrentCore",
            dependencies: ["Bencode"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),

        // Networking & peer discovery: HTTP/HTTPS & UDP trackers, Kademlia DHT, LSD, TCP peers
        .target(
            name: "TorrentNetwork",
            dependencies: ["Bencode", "TorrentCore"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),

        // Orchestration & disk I/O: PieceStore, TorrentSession, ResumeStore, TorrentManager
        .target(
            name: "TorrentEngine",
            dependencies: ["Bencode", "TorrentCore", "TorrentNetwork"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),

        // Full native macOS SwiftUI interface (macOS 15+ baseline, macOS 26+ Liquid Glass enhancements)
        .target(
            name: "SwiftTorUI",
            dependencies: ["TorrentCore", "TorrentNetwork", "TorrentEngine"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),

        // Pure AppKit macOS app (zero SwiftUI imports or linkage) with full feature & layout parity
        .executableTarget(
            name: "SwiftTorAppKit",
            dependencies: ["TorrentCore", "TorrentNetwork", "TorrentEngine"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),

        // Lightweight CLI for headless inspection & downloads
        .executableTarget(
            name: "SwiftTorCLI",
            dependencies: ["TorrentCore", "TorrentEngine"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),

        // Test suites (Swift Testing)
        .testTarget(
            name: "BencodeTests",
            dependencies: ["Bencode"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "TorrentCoreTests",
            dependencies: ["Bencode", "TorrentCore"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "TorrentEngineTests",
            dependencies: ["Bencode", "TorrentCore", "TorrentNetwork", "TorrentEngine"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        )
    ]
)
