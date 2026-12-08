import Foundation
import Observation

/// What the settings card shows about the external MCP server. Written by the composition root from
/// the adapter's state, so views never see the adapter.
@Observable
@MainActor
final class ExternalAccessStatus {
    enum State: Equatable {
        case stopped
        case running(port: Int)
        case failed(String)
    }

    var state: State = .stopped
    /// Tool groups available (id, title), for the per-group switches.
    var groups: [(id: String, title: String)] = []

    init() {}
}
