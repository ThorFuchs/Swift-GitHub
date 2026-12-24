// swift-tools-version: 6.4
// SPDX-License-Identifier: Apache-2.0
import PackageDescription

let package = Package(
    name: "Swift-GitHub",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "GitHubAPI", targets: ["GitHubAPI"]),
        .library(name: "GitHubWorkspace", targets: ["GitHubWorkspace"]),
    ],
    dependencies: [
        .package(url: "https://github.com/ThorFuchs/Swift-JSON.git", "1.12.0"..<"3.0.0"),
    ],
    targets: [
        .target(
            name: "GitHubAPI",
            dependencies: [
                .product(name: "JSON", package: "Swift-JSON"),
            ],
            swiftSettings: [
                .enableUpcomingFeature("ExistentialAny"),
                .enableUpcomingFeature("InternalImportsByDefault"),
            ]
        ),
        .target(
            name: "GitHubWorkspace",
            dependencies: [
                "GitHubAPI",
                .product(name: "JSON", package: "Swift-JSON"),
            ],
            swiftSettings: [
                .enableUpcomingFeature("ExistentialAny"),
                .enableUpcomingFeature("InternalImportsByDefault"),
            ]
        ),
        .testTarget(
            name: "GitHubAPITests",
            dependencies: ["GitHubAPI"]
        ),
        .testTarget(
            name: "GitHubWorkspaceTests",
            dependencies: ["GitHubWorkspace", "GitHubAPI"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
