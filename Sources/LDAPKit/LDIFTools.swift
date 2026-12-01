import Foundation

/// Realce de sintaxe de LDIF, linha a linha (faixas em UTF-16, para NSAttributedString).
public enum LDIFSyntax {
    public enum Kind: Sendable, Equatable {
        case comment, keyword, attribute, separator, value, dnValue, base64Value, urlValue, continuation, error
    }

    public struct Token: Sendable, Equatable {
        public let range: NSRange
        public let kind: Kind
    }

    static let keywords: Set<String> = ["version", "changetype", "newrdn", "deleteoldrdn", "newsuperior", "control"]
    static let modifyOps: Set<String> = ["add", "delete", "replace", "increment"]

    public static func tokens(line: String) -> [Token] {
        let ns = line as NSString
        let len = ns.length
        guard len > 0 else { return [] }
        if line.hasPrefix("#") { return [Token(range: NSRange(location: 0, length: len), kind: .comment)] }
        if line.hasPrefix(" ") { return [Token(range: NSRange(location: 0, length: len), kind: .continuation)] }
        if line == "-" { return [Token(range: NSRange(location: 0, length: 1), kind: .separator)] }
        let colon = ns.range(of: ":")
        guard colon.location != NSNotFound, colon.location > 0 else {
            return [Token(range: NSRange(location: 0, length: len), kind: .error)]
        }
        let name = ns.substring(to: colon.location)
        let lname = name.lowercased()
        var out: [Token] = []
        let nameKind: Kind = lname == "dn" || keywords.contains(lname) || modifyOps.contains(lname) ? .keyword : .attribute
        out.append(Token(range: NSRange(location: 0, length: colon.location), kind: nameKind))

        var sepEnd = colon.location + 1
        var valueKind: Kind = lname == "dn" || lname == "newsuperior" ? .dnValue : .value
        if sepEnd < len {
            let next = ns.character(at: sepEnd)
            if next == 58 /* : */ { sepEnd += 1; valueKind = .base64Value }
            else if next == 60 /* < */ { sepEnd += 1; valueKind = .urlValue }
        }
        if lname == "changetype" { valueKind = .keyword }
        if modifyOps.contains(lname) { valueKind = .attribute }
        out.append(Token(range: NSRange(location: colon.location, length: sepEnd - colon.location), kind: .separator))
        if sepEnd < len {
            out.append(Token(range: NSRange(location: sepEnd, length: len - sepEnd), kind: valueKind))
        }
        return out
    }
}

/// Aplica registros LDIF numa conexão.
public enum LDIFExecutor {
    public struct Result: Sendable, Identifiable, Equatable {
        public let index: Int
        public let dn: String
        public let operation: String
        /// nil = sucesso.
        public let error: String?
        public var id: Int { index }
        public var ok: Bool { error == nil }
    }

    public static func operation(_ r: LDIF.Record) -> String {
        switch r {
        case .content, .add: return "add"
        case .delete: return "delete"
        case .modify: return "modify"
        case .modrdn: return "modrdn"
        }
    }

    /// Executa em ordem. Com `continueOnError` falso, para no primeiro erro (os seguintes não são tentados).
    public static func apply(_ records: [LDIF.Record], on connection: LDAPConnection, continueOnError: Bool,
                             progress: (@Sendable (Int) -> Void)? = nil) async -> [Result] {
        var results: [Result] = []
        for (i, rec) in records.enumerated() {
            progress?(i)
            do {
                switch rec {
                case .content(let e), .add(let e):
                    try await connection.add(dn: e.dn, attributes: e.attributes)
                case .delete(let dn):
                    try await connection.delete(dn: dn)
                case .modify(let dn, let mods):
                    try await connection.modify(dn: dn, modifications: mods)
                case .modrdn(let dn, let newRDN, let del, let sup):
                    try await connection.rename(dn: dn, newRDN: newRDN, newParent: sup, deleteOldRDN: del)
                }
                results.append(Result(index: i, dn: rec.dn, operation: operation(rec), error: nil))
            } catch {
                results.append(Result(index: i, dn: rec.dn, operation: operation(rec), error: error.localizedDescription))
                if !continueOnError { break }
            }
        }
        return results
    }
}

/// Modelos de registro para inserir no editor.
public enum LDIFTemplates {
    public static func add(parent: String) -> String {
        """
        dn: cn=novo,\(parent)
        changetype: add
        objectClass: top
        objectClass: person
        cn: novo
        sn: Sobrenome

        """
    }

    public static func modify(dn: String) -> String {
        """
        dn: \(dn)
        changetype: modify
        replace: description
        description: novo valor
        -
        add: mail
        mail: exemplo@exemplo.com
        -

        """
    }

    public static func delete(dn: String) -> String {
        "dn: \(dn)\nchangetype: delete\n\n"
    }

    public static func modrdn(dn: String) -> String {
        "dn: \(dn)\nchangetype: modrdn\nnewrdn: \(DN.rdn(dn))-novo\ndeleteoldrdn: 1\n\n"
    }
}
