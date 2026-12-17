// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "QuotaTray",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .executable(name: "QuotaTray", targets: ["QuotaTray"]),
    ],
    targets: [
        .executableTarget(
            name: "QuotaTray",
            path: "Sources/QuotaTray"
        ),
    ]
)
