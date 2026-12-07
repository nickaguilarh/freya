import SwiftUI

extension AppSettings {
    /// Two-way binding to one preference. Writes go through `update`, which saves and applies live.
    func binding<Value>(_ keyPath: WritableKeyPath<Preferences, Value>) -> Binding<Value> {
        Binding(get: { self.preferences[keyPath: keyPath] },
                set: { newValue in self.update { $0[keyPath: keyPath] = newValue } })
    }

    /// Same, for an `Int` preference edited with a `Slider`.
    func doubleBinding(_ keyPath: WritableKeyPath<Preferences, Int>) -> Binding<Double> {
        Binding(get: { Double(self.preferences[keyPath: keyPath]) },
                set: { newValue in self.update { $0[keyPath: keyPath] = Int(newValue.rounded()) } })
    }
}
