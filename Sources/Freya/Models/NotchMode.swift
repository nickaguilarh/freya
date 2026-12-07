import Foundation

/// What the expanded notch is showing.
enum NotchMode: String, CaseIterable, Equatable {
    case chat
    case teleprompter
}

/// How much a module needs the notch to stay put. Modules report it as they are used.
enum Interaction: Equatable {
    /// Nothing special: the notch can collapse when the pointer leaves.
    case none
    /// In use (a draft is being typed, a reply is pending): don't auto-collapse.
    case active
    /// Reading (teleprompter): don't auto-collapse and ignore clicks outside. Escape still closes.
    case pinned
}

/// Why the user wants the notch closed.
enum DismissReason: Equatable {
    case outsideClick
    case escape
}
