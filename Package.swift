// swift-tools-version: 6.2
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "HomeAutomationKit",
    defaultLocalization: "en",
    platforms: [.macOS(.v15), .iOS(.v18), .macCatalyst(.v18)],
    products: [
        // Products define the executables and libraries a package produces, making them visible to other packages.
        .library(
            name: "HomeAutomationKit",
            targets: ["Adapter", "HAHomeKitModels", "HAModels", "HAImplementations", "HAApplicationLayer", "Shared", "StarActorSystem"]
        ),
        // The server without its entry point: a private package builds its own executable on it and passes
        // `ServerPlugin`s to `runServer(plugins:)`.
        .library(
            name: "ServerKit",
            targets: ["ServerKit"]
        ),
        .library(
            name: "ControllerKit",
            targets: ["Controller"]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/vapor/vapor.git", exact: "4.122.4"),
        // 🗄 An ORM for SQL and NoSQL databases.
        .package(url: "https://github.com/vapor/fluent.git", exact: "4.13.0"),
        // 🐬 Fluent driver for MySQL.
        .package(url: "https://github.com/vapor/fluent-mysql-driver.git", exact: "4.8.0"),
        // open api generator
        .package(url: "https://github.com/apple/swift-openapi-generator", exact: "1.14.4"),
        .package(url: "https://github.com/swift-server/swift-openapi-vapor", exact: "1.2.0"),
        .package(url: "https://github.com/pointfreeco/swift-dependencies", exact: "1.17.2"),
        .package(url: "https://github.com/apple/swift-openapi-runtime", exact: "1.13.4"),
        .package(url: "https://github.com/apple/swift-openapi-urlsession", exact: "1.4.0"),
        // TCA and related
        .package(url: "https://github.com/pointfreeco/swift-composable-architecture",
                 exact: "1.26.2",
                 traits: [
                    "ComposableArchitecture2Deprecations",
                    "ComposableArchitecture2DeprecationOverloads"
                 ]),
        .package(url: "https://github.com/pointfreeco/swift-sharing", exact: "2.10.1"),
        .package(url: "https://github.com/pointfreeco/swift-snapshot-testing", exact: "1.19.7"),
        // other stuff
        .package(url: "https://github.com/vapor/apns.git", exact: "5.1.0"),
        .package(url: "https://github.com/apple/swift-log.git", exact: "1.17.2"),
        .package(url: "https://github.com/chrisaljoudi/swift-log-oslog.git", exact: "0.2.2"),
        .package(url: "https://github.com/juliankahnert/TibberSwift.git", branch: "fix/linux-foundation-networking"),
        // Capped at 7.x: vapor/apns 5.1.0 requires apnswift 7.0.1..<8.0.0.
        .package(url: "https://github.com/swift-server-community/APNSwift", exact: "7.1.0")
    ],
    targets: [
        // Thin executable: starts the server without plugins. The Dockerfile builds this product.
        .executableTarget(
            name: "Server",
            dependencies: ["ServerKit"]
        ),
        .target(
            name: "ServerKit",
            dependencies: [
                "Adapter",
                "HAHomeKitModels",
                "HAModels",
                "HAApplicationLayer",
                "HAImplementations",
                "Shared",
                "StarActorSystem",
                .product(name: "Logging", package: "swift-log"),
                .product(name: "Fluent", package: "fluent"),
                .product(name: "FluentMySQLDriver", package: "fluent-mysql-driver"),
                .product(name: "Vapor", package: "vapor"),
                .product(name: "OpenAPIVapor", package: "swift-openapi-vapor"),
                .product(name: "Dependencies", package: "swift-dependencies"),
                .product(name: "VaporAPNS", package: "apns"),
                .product(name: "APNSCore", package: "APNSwift"),
                .product(name: "APNSURLSession", package: "APNSwift")
            ],
            plugins: [
                .plugin(name: "OpenAPIGenerator", package: "swift-openapi-generator")
            ]
        ),
        .target(
            name: "Shared",
            dependencies: [
                .product(name: "Logging", package: "swift-log"),
                .product(name: "LoggingOSLog", package: "swift-log-oslog", condition: .when(platforms: [.macOS, .iOS, .macCatalyst, .tvOS, .watchOS, .visionOS])),
            ]
        ),
        .target(
            name: "StarActorSystem",
            dependencies: [
                "Shared",
                .product(name: "Logging", package: "swift-log")
            ]
        ),
        .target(
            name: "Adapter",
            dependencies: [
                "HAHomeKitModels",
                "HAModels",
                "Shared",
                "StarActorSystem",
            ],
            resources: [.process("Localizable.xcstrings")]
        ),
        .target(
            name: "HAModels",
            dependencies: [
                "Shared"
            ]
        ),
        // The format between adapter and server (raw reports, inventory, read requests) and the table of HomeKit
        // types. Imported by Adapter and Server only, never by the Controller.
        .target(
            name: "HAHomeKitModels",
            dependencies: [
                "HAModels"
            ]
        ),
        .target(
            name: "HAImplementations",
            dependencies: [
                .product(name: "Logging", package: "swift-log"),
                "HAModels",
                "TibberSwift"
            ]
        ),
        .target(
            name: "HAApplicationLayer",
            dependencies: [
                "HAModels",
                "Shared"
            ]
        ),
        .target(
            name: "ServerClient",
            dependencies: [
                "HAModels",
                .product(name: "Logging", package: "swift-log"),
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
                .product(name: "OpenAPIURLSession", package: "swift-openapi-urlsession")
            ],
            plugins: [
                .plugin(name: "OpenAPIGenerator", package: "swift-openapi-generator")
            ]
        ),
        .target(
            name: "Controller",
            dependencies: [
                .product(name: "ComposableArchitecture", package: "swift-composable-architecture"),
                .product(name: "Dependencies", package: "swift-dependencies"),
                .product(name: "Sharing", package: "swift-sharing"),
                "HAModels",
                "Shared",
                "ServerClient",
            ],
            path: "Sources/Controller",
            resources: [.process("Localizable.xcstrings")]
        ),
        .testTarget(
            name: "SharedTests",
            dependencies: [
                "Shared",
                "HAModels"
            ]
        ),
        .testTarget(
            name: "HomeAutomationKitTests",
            dependencies: [
                .product(name: "Logging", package: "swift-log"),
                "Adapter",
                "HAHomeKitModels",
                "HAModels",
                "HAImplementations",
                "HAApplicationLayer"
            ]
        ),
        .testTarget(
            name: "HAHomeKitModelsTests",
            dependencies: [
                "HAHomeKitModels",
                "HAModels"
            ]
        ),
        .testTarget(
            name: "ControllerTests",
            dependencies: [
                "Controller",
                .product(name: "SnapshotTesting", package: "swift-snapshot-testing")
            ],
            path: "Tests/ControllerTests"
        ),
        .testTarget(
            name: "ServerTests",
            dependencies: [
                .product(name: "Logging", package: "swift-log"),
                .product(name: "XCTVapor", package: "vapor"),
                "ServerKit",
                "HAHomeKitModels",
                "HAModels"
            ],
            path: "Tests/ServerTests"
        ),
        .testTarget(
            name: "StarActorSystemTests",
            dependencies: [
                "StarActorSystem",
                "HAHomeKitModels",
                // needed for the golden thunk-ID test of the receiver actors in module Adapter
                "Adapter",
                .product(name: "Logging", package: "swift-log")
            ]
        ),
    ]
)
