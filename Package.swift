// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OnlookSwitch",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "OnlookSwitch", targets: ["OnlookSwitchApp"])],
    targets: [
        .target(name: "OnlookSwitchCore"),
        .executableTarget(name: "OnlookSwitchApp", dependencies: ["OnlookSwitchCore"], exclude: ["Info.plist"]),
        .executableTarget(name: "OnlookSwitchChecks", dependencies: ["OnlookSwitchCore"], path: "Checks")
    ]
)
