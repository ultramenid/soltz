// Soltz: SwiftUI's @ViewState is a macro without Xcode; the wrapper itself is not.
import SwiftUI
typealias ViewState<Value> = SwiftUI.State<Value>
