import Foundation

/// Hash NT (NTLM) usado em `sambaNTPassword` (schema `sambaSamAccount`): MD4 da senha em UTF-16LE,
/// gravado como 32 dígitos hexadecimais em maiúsculas.
public enum NTHash {
    public static let attribute = "sambaNTPassword"
    public static let lmAttribute = "sambaLMPassword"
    public static let pwdLastSetAttribute = "sambaPwdLastSet"

    /// Valor para `sambaNTPassword` (ex.: "password" → "8846F7EAEE8FB117AD06BDD830B7586C").
    public static func hash(_ password: String) -> String {
        var utf16le = Data()
        for unit in password.utf16 { utf16le.append(UInt8(unit & 0xFF)); utf16le.append(UInt8(unit >> 8)) }
        return MD4.digest(utf16le).map { String(format: "%02X", $0) }.joined()
    }

    /// Confere uma senha com um valor armazenado; nil se o valor não for um hash NT válido.
    public static func verify(_ password: String, against stored: String) -> Bool? {
        guard isValid(stored) else { return nil }
        return hash(password) == stored.uppercased()
    }

    /// 32 dígitos hexadecimais (o Samba grava em maiúsculas, mas aceita minúsculas).
    public static func isValid(_ value: String) -> Bool {
        value.count == 32 && value.allSatisfy(\.isHexDigit)
    }

    public static func isNTAttribute(_ name: String) -> Bool { name.lowercased() == attribute.lowercased() }
    public static func isLMAttribute(_ name: String) -> Bool { name.lowercased() == lmAttribute.lowercased() }

    /// A entrada usa o schema do Samba (objectClass sambaSamAccount ou já tem sambaNTPassword).
    public static func isSambaAccount(_ entry: LDAPEntry) -> Bool {
        entry.objectClasses.contains { $0.lowercased() == "sambasamaccount" } || entry.attribute(attribute) != nil
    }

    /// Modificações para trocar a senha Samba: grava o hash NT, atualiza `sambaPwdLastSet` (segundos desde
    /// 1970, como o `smbpasswd`) e, se pedido, remove o hash LM antigo, que deixaria de corresponder à senha.
    public static func modifications(for password: String, entry: LDAPEntry, updatePwdLastSet: Bool,
                                     removeLM: Bool, now: Date = Date()) -> [LDAPModification] {
        var mods = [LDAPModification(.replace, attribute, strings: [hash(password)])]
        if updatePwdLastSet {
            mods.append(LDAPModification(.replace, pwdLastSetAttribute, strings: [String(Int(now.timeIntervalSince1970))]))
        }
        if removeLM, let lm = entry.attribute(lmAttribute), !lm.values.isEmpty {
            mods.append(LDAPModification(.delete, lmAttribute, lm.values))
        }
        return mods
    }
}

/// MD4 (RFC 1320). Só para o hash NT: o MD4 é inseguro e não deve ser usado para mais nada.
enum MD4 {
    static func digest(_ message: Data) -> [UInt8] {
        var a0: UInt32 = 0x67452301, b0: UInt32 = 0xefcdab89, c0: UInt32 = 0x98badcfe, d0: UInt32 = 0x10325476
        var bytes = [UInt8](message)
        let bitLength = UInt64(message.count) * 8
        bytes.append(0x80)
        while bytes.count % 64 != 56 { bytes.append(0) }
        for i in 0..<8 { bytes.append(UInt8((bitLength >> (8 * UInt64(i))) & 0xFF)) }

        func rotl(_ x: UInt32, _ n: UInt32) -> UInt32 { (x << n) | (x >> (32 - n)) }
        for chunk in stride(from: 0, to: bytes.count, by: 64) {
            var x = [UInt32](repeating: 0, count: 16)
            for i in 0..<16 {
                let o = chunk + i * 4
                x[i] = UInt32(bytes[o]) | UInt32(bytes[o + 1]) << 8 | UInt32(bytes[o + 2]) << 16 | UInt32(bytes[o + 3]) << 24
            }
            var a = a0, b = b0, c = c0, d = d0
            // Rodada 1: F(x,y,z) = (x & y) | (~x & z)
            for i in 0..<16 {
                let f = (b & c) | (~b & d)
                let s: [UInt32] = [3, 7, 11, 19]
                let t = rotl(a &+ f &+ x[i], s[i % 4])
                (a, b, c, d) = (d, t, b, c)
            }
            // Rodada 2: G(x,y,z) = (x & y) | (x & z) | (y & z), constante 0x5A827999
            for i in 0..<16 {
                let k = (i % 4) * 4 + i / 4
                let g = (b & c) | (b & d) | (c & d)
                let s: [UInt32] = [3, 5, 9, 13]
                let t = rotl(a &+ g &+ x[k] &+ 0x5A827999, s[i % 4])
                (a, b, c, d) = (d, t, b, c)
            }
            // Rodada 3: H(x,y,z) = x ^ y ^ z, constante 0x6ED9EBA1
            let order = [0, 8, 4, 12, 2, 10, 6, 14, 1, 9, 5, 13, 3, 11, 7, 15]
            for i in 0..<16 {
                let h = b ^ c ^ d
                let s: [UInt32] = [3, 9, 11, 15]
                let t = rotl(a &+ h &+ x[order[i]] &+ 0x6ED9EBA1, s[i % 4])
                (a, b, c, d) = (d, t, b, c)
            }
            a0 = a0 &+ a; b0 = b0 &+ b; c0 = c0 &+ c; d0 = d0 &+ d
        }
        var out: [UInt8] = []
        for v in [a0, b0, c0, d0] { for i in 0..<4 { out.append(UInt8((v >> (8 * UInt32(i))) & 0xFF)) } }
        return out
    }
}
