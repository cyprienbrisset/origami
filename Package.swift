// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "Origami",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "origami", targets: ["origami"]),
        .executable(name: "OrigamiApp", targets: ["OrigamiApp"]),
        .executable(name: "origami-engine", targets: ["origami-engine"]),
        .library(name: "OrigamiBranching", targets: ["OrigamiBranching"]),
        .library(name: "OrigamiPersistence", targets: ["OrigamiPersistence"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", exact: "1.5.0"),
        .package(url: "https://github.com/jpsim/Yams.git", exact: "5.1.3"),
    ],
    targets: [
        .target(name: "OrigamiCore", path: "Packages/OrigamiCore/Sources"),
        .target(
            name: "OrigamiEngine",
            dependencies: ["OrigamiCore", "OrigamiDomain", .product(name: "Yams", package: "Yams")],
            path: "Packages/OrigamiEngine/Sources"
        ),
        .target(
            name: "OrigamiVirtualization",
            dependencies: ["OrigamiCore"],
            path: "Packages/OrigamiVirtualization/Sources",
            linkerSettings: [.linkedFramework("Virtualization")]
        ),
        .target(
            name: "OrigamiPress",
            dependencies: ["OrigamiCore", "OrigamiDomain", "OrigamiBranching", "OrigamiEngine"],
            path: "Packages/OrigamiPress/Sources",
            linkerSettings: [.linkedFramework("Security")]
        ),
        .target(
            name: "OrigamiGit",
            dependencies: ["OrigamiCore", "OrigamiDomain", "OrigamiBranching"],
            path: "Packages/OrigamiGit/Sources"
        ),
        .target(
            name: "OrigamiPrecrease",
            dependencies: ["OrigamiCore", "OrigamiDomain", .product(name: "Yams", package: "Yams")],
            path: "Packages/OrigamiPrecrease/Sources"
        ),
        .target(
            name: "OrigamiPrefold",
            dependencies: ["OrigamiCore", "OrigamiDomain", "OrigamiBranching", "OrigamiEngine", "OrigamiPress", "OrigamiPrecrease", "OrigamiGit"],
            path: "Packages/OrigamiPrefold/Sources"
        ),
        .executableTarget(
            name: "origami-engine",
            dependencies: [
                "OrigamiVirtualization",
                "OrigamiEngine",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            path: "CLI/origami-engine"
        ),
        .target(name: "OrigamiDomain", dependencies: ["OrigamiCore"], path: "Packages/OrigamiDomain/Sources"),
        .target(name: "OrigamiDiff", dependencies: ["OrigamiDomain"], path: "Packages/OrigamiDiff/Sources"),
        .target(name: "OrigamiMerge", dependencies: ["OrigamiDomain", "OrigamiDiff"], path: "Packages/OrigamiMerge/Sources"),
        .target(
            name: "OrigamiBranching",
            dependencies: ["OrigamiCore", "OrigamiDomain", "OrigamiDiff", "OrigamiMerge"],
            path: "Packages/OrigamiBranching/Sources"
        ),
        .target(
            name: "OrigamiPersistence",
            dependencies: ["OrigamiCore", "OrigamiDomain", "OrigamiBranching"],
            path: "Packages/OrigamiPersistence/Sources",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "origami",
            dependencies: [
                "OrigamiCore",
                "OrigamiDomain",
                "OrigamiDiff",
                "OrigamiMerge",
                "OrigamiBranching",
                "OrigamiPersistence",
                "OrigamiEngine",
                "OrigamiPress",
                "OrigamiGit",
                "OrigamiPrecrease",
                "OrigamiPrefold",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            path: "CLI/origami"
        ),
        .executableTarget(
            name: "OrigamiApp",
            dependencies: [
                "OrigamiCore",
                "OrigamiDomain",
                "OrigamiDiff",
                "OrigamiMerge",
                "OrigamiBranching",
                "OrigamiPersistence",
                "OrigamiEngine",
                "OrigamiPress",
                "OrigamiVirtualization",
                "OrigamiPrecrease",
                "OrigamiPrefold",
            ],
            path: "Applications/Origami",
            linkerSettings: [.linkedFramework("LocalAuthentication")]
        ),

        .testTarget(name: "OrigamiCoreTests", dependencies: ["OrigamiCore"], path: "Packages/OrigamiCore/Tests"),
        .testTarget(name: "OrigamiCLITests", dependencies: ["origami"], path: "CLI/Tests"),
        .testTarget(name: "OrigamiPrecreaseTests", dependencies: ["OrigamiPrecrease"], path: "Packages/OrigamiPrecrease/Tests"),
        .testTarget(name: "OrigamiPrefoldTests", dependencies: ["OrigamiPrefold"], path: "Packages/OrigamiPrefold/Tests"),
        .testTarget(name: "OrigamiGitTests", dependencies: ["OrigamiGit"], path: "Packages/OrigamiGit/Tests"),
        .testTarget(name: "OrigamiEngineTests", dependencies: ["OrigamiEngine"], path: "Packages/OrigamiEngine/Tests"),
        .testTarget(
            name: "OrigamiPressTests",
            dependencies: ["OrigamiPress"],
            path: "Packages/OrigamiPress/Tests"
        ),
        .testTarget(
            name: "OrigamiVirtualizationTests",
            dependencies: ["OrigamiVirtualization"],
            path: "Packages/OrigamiVirtualization/Tests"
        ),
        .testTarget(name: "OrigamiDomainTests", dependencies: ["OrigamiDomain"], path: "Packages/OrigamiDomain/Tests"),
        .testTarget(name: "OrigamiDiffTests", dependencies: ["OrigamiDiff"], path: "Packages/OrigamiDiff/Tests"),
        .testTarget(name: "OrigamiMergeTests", dependencies: ["OrigamiMerge"], path: "Packages/OrigamiMerge/Tests"),
        .testTarget(name: "OrigamiBranchingTests", dependencies: ["OrigamiBranching"], path: "Packages/OrigamiBranching/Tests"),
        .testTarget(
            name: "OrigamiPersistenceTests",
            dependencies: ["OrigamiPersistence", "OrigamiBranching"],
            path: "Packages/OrigamiPersistence/Tests"
        ),
    ],
    swiftLanguageModes: [.v6]
)
