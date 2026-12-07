import Foundation
import Observation

/// Observable state read by the SwiftUI views and written by `NotchInteractor`.
@Observable
@MainActor
final class NotchState {
    var isExpanded = false
    var mode = NotchMode.chat
    var geometry: NotchGeometry
    var behavior: NotchBehavior
    /// Size of the expanded panel (a personalization setting).
    var expandedSize = CGSize(width: 440, height: 260)

    init(geometry: NotchGeometry, behavior: NotchBehavior = .standard) {
        self.geometry = geometry
        self.behavior = behavior
    }

    /// Panel size for the current state.
    var currentSize: CGSize {
        isExpanded ? expandedSize : geometry.collapsedSize
    }

    /// Panel frame for the current state, in screen coordinates.
    var targetFrame: CGRect {
        geometry.frame(for: currentSize)
    }
}
