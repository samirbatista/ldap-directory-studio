import Foundation
import LDAPCore

extension LDAPConnection {
    /// Lista as entradas de schema do cn=config (requer permissão de leitura em cn=config).
    public func configSchemaEntries() async throws -> [ConfigSchemaEntry] {
        let r = try await search(base: OpenLDAPConfig.schemaBase, scope: .oneLevel, filter: "(objectClass=olcSchemaConfig)",
                                 attributes: ["cn", "olcAttributeTypes", "olcObjectClasses"], sizeLimit: 0, paged: false)
        return r.entries.map { e in
            ConfigSchemaEntry(dn: e.dn, name: OpenLDAPConfig.displayName(e.first("cn") ?? DN.rdn(e.dn)),
                              attributeTypes: e.strings("olcAttributeTypes"), objectClasses: e.strings("olcObjectClasses"))
        }
        .sorted { a, b in
            func order(_ dn: String) -> Int {
                Int(dn.firstMatch(of: /\{(\d+)\}/)?.1 ?? "") ?? Int.max
            }
            return order(a.dn) < order(b.dn)
        }
    }
}

extension LDAPConnection {
    public func apply(_ plan: SchemaChangePlan) async throws {
        for op in plan.operations {
            do {
                switch op {
                case .add(let dn, let attrs): try await add(dn: dn, attributes: attrs)
                case .modify(let dn, let mods): try await modify(dn: dn, modifications: mods)
                }
            } catch let e as LDAPError {
                throw SchemaWriteError.explain(e, operation: op)
            }
        }
    }
}

enum SchemaWriteError {
    static func explain(_ e: LDAPError, operation: SchemaChangePlan.Operation) -> LDAPError {
        let dn: String
        let isDelete: Bool
        switch operation {
        case .add(let d, _): dn = d; isDelete = false
        case .modify(let d, let mods): dn = d; isDelete = mods.contains { $0.operation == .delete }
        }
        var hint: String?
        switch e.code {
        case 50: hint = "Sem permissão: grave o schema com um usuário que administre \(dn.lowercased().hasSuffix("cn=config") ? "o cn=config (ex.: cn=admin,cn=config)" : "o schema do servidor")."
        case 53 where isDelete:
            hint = "O servidor recusou alterar/remover o elemento existente (versões antigas do OpenLDAP não suportam, e nenhum servidor remove elementos em uso por outras definições ou entradas). Alternativa: crie um elemento novo com outro OID."
        case 21 where dn.lowercased().hasPrefix("cn=subschema"):
            hint = "Este servidor não aceita alterações no subschema; no OpenLDAP grave no cn=config."
        case 32: hint = "Entrada \(dn) não existe."
        case 68: hint = "Já existe uma entrada de schema com esse nome."
        default: break
        }
        guard let hint else { return e }
        return LDAPError(code: e.code, message: e.message, diagnostic: [e.diagnostic, hint].compactMap { $0 }.joined(separator: " — "))
    }
}
