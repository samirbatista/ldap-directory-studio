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
            name: "CLDAPSASL",
            linkerSettings: [.linkedLibrary("ldap"), .linkedFramework("GSS"), .linkedFramework("Security")]
        ),
        .target(
            name: "LDAPKit",
            dependencies: ["CLDAPSASL"],
            linkerSettings: [.linkedLibrary("ldap"), .linkedFramework("GSS")]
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
