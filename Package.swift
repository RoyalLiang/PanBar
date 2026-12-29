// swift-tools-version: 5.9
import PackageDescription
import Foundation

// Keep the portable suite usable offline. Point PANBAR_GRDB_PATH at a local
// GRDB.swift 6.x checkout to include the same database sources as the Mac app.
let infrastructure = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("PanBar/Infrastructure")
var excluded = ["App", "MenuBar", "Onboarding", "Popover", "Resources", "Settings"]
excluded += try FileManager.default.contentsOfDirectory(atPath: infrastructure.path)
    .filter { $0 != "I18n.swift" }.map { "Infrastructure/" + $0 }
var sources = ["Domain", "Infrastructure/I18n.swift", "Data/HTTP", "Data/Providers", "Data/FX"]
var packages: [Package.Dependency] = []
var libraries: [Target.Dependency] = []
if let path = ProcessInfo.processInfo.environment["PANBAR_GRDB_PATH"], !path.isEmpty {
    packages.append(.package(name: "GRDB", path: path))
    libraries.append(.product(name: "GRDB", package: "GRDB"))
    sources.append("Data/Persistence")
} else {
    excluded.append("Data/Persistence")
}

let package = Package(
    name: "PanBarCore",
    platforms: [.macOS(.v13)],
    dependencies: packages,
    targets: [
        .target(name: "PanBarCore", dependencies: libraries, path: "PanBar",
                exclude: excluded, sources: sources),
        .executableTarget(name: "panbar-monitor", dependencies:["PanBarCore"], path:"Monitor"),
        .testTarget(name: "PanBarCoreTests", dependencies: ["PanBarCore"] + libraries, path: "PanBarTests")
    ]
)
