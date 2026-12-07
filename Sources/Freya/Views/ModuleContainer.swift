import SwiftUI

/// Slot in the expanded notch that hosts the active module's view.
struct ModuleContainer<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
