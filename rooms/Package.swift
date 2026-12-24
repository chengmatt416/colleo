// swift-tools-version: 6.2
// The engine of Colleo's sandboxes: one small program per running room. It is
// an optional download, not part of Colleo.app, because it needs macOS 26.
import PackageDescription

let package = Package(
    name: "ColleoRooms",
    platforms: [.macOS("26.0")],
    dependencies: [
        // Apple's library, Apache-2.0. The version is fixed: vminit and the kernel belong to it.
        .package(url: "https://github.com/apple/containerization.git", exact: "0.61.0")
    ],
    targets: [
        .executableTarget(
            name: "colleo-room",
            dependencies: [
                .product(name: "Containerization", package: "containerization"),
                .product(name: "ContainerizationOCI", package: "containerization"),
                .product(name: "ContainerizationExtras", package: "containerization"),
            ],
            linkerSettings: [.linkedFramework("Virtualization")]
        )
    ]
)
