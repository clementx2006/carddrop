// swift-tools-version: 6.4
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

var dependencies: [Package.Dependency] = []
var coreDependencies: [Target.Dependency] = []
#if os(Linux)
dependencies.append(.package(url: "https://github.com/apple/swift-crypto.git", exact: "5.4.0"))
coreDependencies.append(.product(name: "Crypto", package: "swift-crypto"))
coreDependencies.append("CLinuxFileIO")
#endif

let package = Package(
    name: "CarddropCore",
    platforms: [.macOS(.v14)],
    products: [
        // Products define the executables and libraries a package produces, making them visible to other packages.
        .library(
            name: "CarddropCore",
            targets: ["CarddropCore"]
        ),
    ],
    dependencies: dependencies,
    targets: [
        // Targets are the basic building blocks of a package, defining a module or a test suite.
        // Targets can depend on other targets in this package and products from dependencies.
        .target(
            name: "CarddropCore",
            dependencies: coreDependencies,
            swiftSettings: [
                .enableUpcomingFeature("ApproachableConcurrency"),
            ],
        ),
        .testTarget(
            name: "CarddropCoreTests",
            dependencies: ["CarddropCore"],
            swiftSettings: [
                .enableUpcomingFeature("ApproachableConcurrency"),
            ],
        ),
    ]
)

#if os(Linux)
package.targets.append(.systemLibrary(name: "CLinuxFileIO"))
#endif
