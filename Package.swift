// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "LDAPStudio",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "LDAPStudio", targets: ["LDAPStudio"]),
        .library(name: "LDAPKit", targets: ["LDAPKit"]),
    ],
    targets: [
        .target(
            name: "LDAPKit",
            linkerSettings: [.linkedLibrary("ldap")]
        ),
        .executableTarget(
            name: "LDAPStudio",
            dependencies: ["LDAPKit"]
        ),
        .testTarget(
            name: "LDAPKitTests",
            dependencies: ["LDAPKit"]
        ),
    ]
)
