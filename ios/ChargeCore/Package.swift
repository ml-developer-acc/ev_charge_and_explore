// swift-tools-version: 5.9
// ChargeCore: the Charge & Explore logic shared by the iPhone app (data, filters, ranking, live status).
// It mirrors app.js on the website, so both rank chargers the same way.
import PackageDescription

let package = Package(
    name: "ChargeCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "ChargeCore", targets: ["ChargeCore"]),
    ],
    targets: [
        .target(name: "ChargeCore"),
        // `swift run CoreCheck` checks the logic against the live data (works without Xcode).
        .executableTarget(name: "CoreCheck", dependencies: ["ChargeCore"]),
    ]
)
