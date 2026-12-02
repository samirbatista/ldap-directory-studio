#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto  // swift-crypto: mesma API fora das plataformas Apple
#endif
import Foundation

/// Gera valores de `userPassword` no formato `{ESQUEMA}base64`.
public enum PasswordHash: String, CaseIterable, Sendable, Identifiable {
    case plain = "Texto puro"
    case sha = "SHA"
    case ssha = "SSHA"
    case sha256 = "SHA-256"
    case ssha256 = "SSHA-256"
    case sha512 = "SHA-512"
    case ssha512 = "SSHA-512"

    public var id: String { rawValue }

    public func hash(_ password: String) -> String {
        let pw = Data(password.utf8)
        func salt() -> Data { Data((0..<8).map { _ in UInt8.random(in: .min ... .max) }) }
        switch self {
        case .plain: return password
        case .sha: return "{SHA}" + Data(Insecure.SHA1.hash(data: pw)).base64EncodedString()
        case .ssha:
            let s = salt(); return "{SSHA}" + (Data(Insecure.SHA1.hash(data: pw + s)) + s).base64EncodedString()
        case .sha256: return "{SHA256}" + Data(SHA256.hash(data: pw)).base64EncodedString()
        case .ssha256:
            let s = salt(); return "{SSHA256}" + (Data(SHA256.hash(data: pw + s)) + s).base64EncodedString()
        case .sha512: return "{SHA512}" + Data(SHA512.hash(data: pw)).base64EncodedString()
        case .ssha512:
            let s = salt(); return "{SSHA512}" + (Data(SHA512.hash(data: pw + s)) + s).base64EncodedString()
        }
    }

    /// Verifica uma senha contra um valor armazenado (para os esquemas suportados).
    public static func verify(_ password: String, against stored: String) -> Bool? {
        guard stored.hasPrefix("{"), let end = stored.firstIndex(of: "}") else { return password == stored }
        let scheme = stored[stored.index(after: stored.startIndex)..<end].uppercased()
        guard let blob = Data(base64Encoded: String(stored[stored.index(after: end)...])) else { return nil }
        let pw = Data(password.utf8)
        func check(_ digestLen: Int, salted: Bool, _ f: (Data) -> Data) -> Bool {
            guard blob.count >= digestLen else { return false }
            let digest = blob.prefix(digestLen)
            let s = salted ? blob.dropFirst(digestLen) : Data()
            return f(pw + s) == digest
        }
        switch scheme {
        case "SHA": return check(20, salted: false) { Data(Insecure.SHA1.hash(data: $0)) }
        case "SSHA": return check(20, salted: true) { Data(Insecure.SHA1.hash(data: $0)) }
        case "SHA256": return check(32, salted: false) { Data(SHA256.hash(data: $0)) }
        case "SSHA256": return check(32, salted: true) { Data(SHA256.hash(data: $0)) }
        case "SHA512": return check(64, salted: false) { Data(SHA512.hash(data: $0)) }
        case "SSHA512": return check(64, salted: true) { Data(SHA512.hash(data: $0)) }
        default: return nil
        }
    }
}
