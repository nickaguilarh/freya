import SwiftUI

/// App entry point. Freya has no regular windows: the notch panel is created and owned by
/// `AppDelegate`, so the SwiftUI scene graph only needs a placeholder scene.
@main
struct FreyaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings { EmptyView() }
    }
}
