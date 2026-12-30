// swift-tools-version: 6.4
// SPDX-License-Identifier: Apache-2.0
import PackageDescription

let package = Package(
    name: "PullRequestReviews",
    platforms: [.macOS(.v15)],
    dependencies: [
        // In your own package, use the repository's URL and a version.
        .package(name: "Swift-GitHub", path: "../.."),
    ],
    targets: [
        .executableTarget(name: "PullRequestReviews", dependencies: [
            .product(name: "GitHubAPI", package: "Swift-GitHub"),
        ]),
    ],
    swiftLanguageModes: [.v6]
)
