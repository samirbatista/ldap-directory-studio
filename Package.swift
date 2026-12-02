// swift-tools-version:6.0
import PackageDescription

// Módulos:
//   LDAPCore   lógica pura (LDIF, DN, schema, ACI, modelos…) — compila em qualquer sistema
//   LDAPKit    LDAPCore + conexão via libldap (OpenLDAP) + Sources/LDAPKit/Platform/
//   LDAPStudio app SwiftUI, só macOS
//
// No Windows não há OpenLDAP para MSVC (o port do vcpkg exclui windows); a conexão lá vai usar a
// wldap32 do sistema. Até isso existir, o pacote no Windows declara só o LDAPCore.
let apple: [Platform] = [.macOS]
let nonApple: [Platform] = [.linux, .windows]

var products: [Product] = [
    .library(name: "LDAPCore", targets: ["LDAPCore"]),
]

var targets: [Target] = [
    .target(
        name: "LDAPCore",
        dependencies: [
            // Fora das plataformas Apple, swift-crypto substitui o CryptoKit (mesma API).
            .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: nonApple)),
        ]
    ),
    .testTarget(
        name: "LDAPCoreTests",
        dependencies: ["LDAPCore"]
    ),
]

#if !os(Windows)
products.append(.library(name: "LDAPKit", targets: ["LDAPKit"]))
targets += [
    .target(
        name: "CLDAPSASL",
        linkerSettings: [
            .linkedLibrary("ldap"),
            .linkedLibrary("lber", .when(platforms: [.linux])),  // no macOS faz parte da libldap
            .linkedFramework("GSS", .when(platforms: apple)),
            .linkedFramework("Security", .when(platforms: apple)),
        ]
    ),
    .target(
        name: "LDAPKit",
        dependencies: ["LDAPCore", "CLDAPSASL"],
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
#endif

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
