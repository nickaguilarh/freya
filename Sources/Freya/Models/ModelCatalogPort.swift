import Foundation

/// Asks the provider which models the current URL and key can use. Also serves as the
/// "Test connection" check: if it returns, the URL and key work.
@MainActor
protocol ModelCatalogPort: AnyObject {
    func availableModels() async throws -> [String]
}
