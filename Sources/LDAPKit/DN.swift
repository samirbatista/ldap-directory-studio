import Foundation

/// Utilidades simples para Distinguished Names (RFC 4514).
public enum DN {
    /// Divide o DN em RDNs respeitando escapes (`\,`) e aspas.
    public static func components(_ dn: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var escaped = false
        var quoted = false
        for ch in dn {
            if escaped {
                current.append(ch); escaped = false; continue
            }
            if ch == "\\" {
                current.append(ch); escaped = true
            } else if ch == "\"" {
                current.append(ch); quoted.toggle()
            } else if (ch == "," || ch == ";") && !quoted {
                parts.append(current.trimmingCharacters(in: .whitespaces)); current = ""
            } else {
                current.append(ch)
            }
        }
        let last = current.trimmingCharacters(in: .whitespaces)
        if !last.isEmpty || !parts.isEmpty { parts.append(last) }
        return parts.filter { !$0.isEmpty }
    }

    public static func rdn(_ dn: String) -> String { components(dn).first ?? dn }

    public static func parent(_ dn: String) -> String {
        components(dn).dropFirst().joined(separator: ",")
    }

    /// `cn=Fulano` -> ("cn", "Fulano"), sem tratar RDNs multivalorados.
    public static func splitRDN(_ rdn: String) -> (attribute: String, value: String)? {
        guard let eq = rdn.firstIndex(of: "=") else { return nil }
        let attr = rdn[..<eq].trimmingCharacters(in: .whitespaces)
        let value = unescape(String(rdn[rdn.index(after: eq)...]).trimmingCharacters(in: .whitespaces))
        return (attr, value)
    }

    public static func escape(_ value: String) -> String {
        var out = ""
        for (i, ch) in value.enumerated() {
            if ",+\"\\<>;=".contains(ch) || (i == 0 && (ch == "#" || ch == " "))
                || (i == value.count - 1 && ch == " ") {
                out.append("\\")
            }
            out.append(ch)
        }
        return out
    }

    public static func unescape(_ value: String) -> String {
        var out = ""
        var it = Array(value)
        if it.count >= 2, it.first == "\"", it.last == "\"" { it = Array(it[1..<(it.count - 1)]) }
        var i = 0
        while i < it.count {
            if it[i] == "\\", i + 1 < it.count {
                if i + 2 < it.count, let b = UInt8(String(it[(i + 1)...(i + 2)]), radix: 16) {
                    out.append(Character(UnicodeScalar(b))); i += 3; continue
                }
                out.append(it[i + 1]); i += 2; continue
            }
            out.append(it[i]); i += 1
        }
        return out
    }

    public static func isDescendant(_ dn: String, of base: String) -> Bool {
        let a = components(dn.lowercased()), b = components(base.lowercased())
        guard a.count > b.count else { return false }
        return Array(a.suffix(b.count)) == b
    }
}
