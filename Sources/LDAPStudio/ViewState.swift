import SwiftUI

/// O SDK atual declara `@State` também como macro (SwiftUIMacros), cujo plugin não vem nas
/// Command Line Tools. Este alias força o uso do property wrapper clássico.
typealias ViewState<Value> = SwiftUI.State<Value>
