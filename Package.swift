// swift-tools-version:6.0
import PackageDescription

// LDAPKit é a parte portável (macOS, e em preparação Windows/Linux); o app LDAPStudio é SwiftUI
// e só existe no macOS. O que depende do sistema fica em Sources/LDAPKit/Platform/.
let apple: [Platform] = [.macOS]
let nonApple: [Platform] = [.linux, .windows]

var products: [Product] = [
    .library(name: "LDAPKit", targets: ["LDAPKit"]),
]

var targets: [Target] = [
    .target(
        name: "CLDAPSASL",
        linkerSettings: [
            .linkedLibrary("ldap"),
            .linkedFramework("GSS", .when(platforms: apple)),
            .linkedFramework("Security", .when(platforms: apple)),
        ]
    ),
    .target(
        name: "LDAPKit",
        dependencies: [
            "CLDAPSASL",
            // Fora das plataformas Apple, swift-crypto substitui o CryptoKit (mesma API).
            .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: nonApple)),
        ],
        linkerSettings: [
            .linkedLibrary("ldap"),
            .linkedFramework("GSS", .when(platforms: apple)),
        ]
    ),
    .testTarget(
        name: "LDAPKitTests",
        dependencies: ["LDAPKit"]
    ),
]

#if os(macOS)
products.append(.executable(name: "LDAPStudio", targets: ["LDAPStudio"]))
targets.append(.executableTarget(name: "LDAPStudio", dependencies: ["LDAPKit"]))
#endif

let package = Package(
    name: "LDAPStudio",
    platforms: [.macOS(.v14)],
    products: products,
    dependencies: [
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0" ..< "5.0.0"),
    ],
    targets: targets
)
