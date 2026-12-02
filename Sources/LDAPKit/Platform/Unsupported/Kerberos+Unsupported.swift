#if !os(macOS)
import Foundation

/// Kerberos ainda não implementado neste sistema (no Windows o caminho previsto é SSPI).
public enum Kerberos {
    public static func credentials() -> [KerberosCredential] { [] }

    public static func acquireTicket(principal: String, password: String) throws {
        throw PlatformInfo.unsupported("Obter ticket Kerberos")
    }

    public static func destroyTicket(principal: String) {}
}
#endif
