// swift-tools-version: 6.2
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
	name: "ISORecorderShared",
	platforms: [.macOS(.v15)],
	products: [
		.library(
			name: "ISORecorderShared",
			targets: ["ISORecorderShared"],
		),
	],
	dependencies: [
		.package(url: "https://github.com/SFSafeSymbols/SFSafeSymbols.git", from: "7.0.0"),
		.package(url: "https://github.com/pointfreeco/swift-dependencies.git", from: "1.10.1"),
		.package(url: "https://github.com/pointfreeco/swift-sharing.git", from: "2.8.1"),
		.package(url: "https://github.com/helje5/NWHTTPProtocol.git", from: "0.1.0"),
		.package(url: "https://github.com/apple/swift-algorithms.git", from: "1.2.1"),
		.package(url: "https://github.com/pointfreeco/swift-snapshot-testing", from: "1.19.4"),
		.package(url: "https://github.com/swiftlang/swift-subprocess.git", from: "0.3.0"),
		.package(url: "https://github.com/getsentry/sentry-cocoa.git", from: "8.50.0"),

		.package(url: "https://github.com/davbeck/swift-propresenter.git", revision: "e53b3255d1d04ae9cbcff99511c124ba65d3f240"),
//		.package(path: "../../../swift-propresenter"),

		.package(url: "https://github.com/davbeck/swift-ndi.git", revision: "2fcbd2cccff7d1bfe7bd9dbf9a5dcf2f6cb7b55b"),
//		.package(path: "../../../swift-ndi"),
	],
	targets: [
		.target(
			name: "ISORecorderShared",
			dependencies: [
				.product(name: "SFSafeSymbols", package: "sfsafesymbols"),
				.product(name: "Sharing", package: "swift-sharing"),
				.product(name: "Dependencies", package: "swift-dependencies"),
				.product(name: "NWHTTPServer", package: "nwhttpprotocol"),
				.product(name: "Algorithms", package: "swift-algorithms"),
				.product(name: "Sentry", package: "sentry-cocoa"),

				.product(name: "ProPresenter", package: "swift-propresenter"),
				.product(name: "NDI", package: "swift-ndi"),
			],
			swiftSettings: [
				.enableUpcomingFeature("MemberImportVisibility"),
				.enableUpcomingFeature("InferIsolatedConformances"),
				.enableUpcomingFeature("NonisolatedNonsendingByDefault"),
				.enableUpcomingFeature("ImmutableWeakCaptures"),
			],
		),
		.testTarget(
			name: "ISORecorderSharedTests",
			dependencies: [
				"ISORecorderShared",
				.product(name: "DependenciesTestSupport", package: "swift-dependencies"),
				.product(name: "SnapshotTesting", package: "swift-snapshot-testing"),
				.product(name: "Subprocess", package: "swift-subprocess"),
			],
			exclude: ["Views/__Snapshots__"],
		),
	],
)
