// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "CtrlLookupMac",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "CtrlLookupCore", targets: ["CtrlLookupCore"]),
        .library(name: "CtrlLookupDictionary", targets: ["CtrlLookupDictionary"]),
        .executable(name: "CtrlLookupDictionarySetup", targets: ["CtrlLookupDictionarySetup"]),
        .executable(name: "CtrlLookupMac", targets: ["CtrlLookupMac"])
    ],
    targets: [
        .target(
            name: "CtrlLookupCore",
            path: "Sources/CtrlLookupCore"
        ),
        .target(
            name: "CtrlLookupDictionary",
            dependencies: ["CtrlLookupCore"],
            path: "Sources/CtrlLookupDictionary",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedLibrary("z")
            ]
        ),
        .executableTarget(
            name: "CtrlLookupDictionarySetup",
            dependencies: ["CtrlLookupCore", "CtrlLookupDictionary"],
            path: "Sources/CtrlLookupDictionarySetup"
        ),
        .executableTarget(
            name: "CtrlLookupMac",
            dependencies: ["CtrlLookupCore", "CtrlLookupDictionary"],
            path: "Sources/CtrlLookupMac",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon")
            ]
        ),
        .executableTarget(
            name: "CtrlLookupTests",
            dependencies: ["CtrlLookupCore", "CtrlLookupDictionary"],
            path: "Tests/CtrlLookupTests",
            linkerSettings: [
                .linkedLibrary("z")
            ]
        )
    ]
)
