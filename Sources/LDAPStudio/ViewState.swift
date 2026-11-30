import SwiftUI

/// O SDK atual declara `@State` também como macro (SwiftUIMacros), cujo plugin não vem nas
/// Command Line Tools. Este alias força o uso do property wrapper clássico.
typealias ViewState<Value> = SwiftUI.State<Value>

extension View {
    /// Área clicável mínima para botões só com ícone (o glifo "minus" tem ~2 pt de altura).
    func iconHitArea() -> some View {
        frame(minWidth: 20, minHeight: 20).contentShape(Rectangle())
    }
}
