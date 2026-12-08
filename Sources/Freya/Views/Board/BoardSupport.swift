import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

/// Payload carried by a drag of a board card.
struct BoardCardDragItem: Codable, Transferable {
    let id: UUID

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .json)
    }
}

extension Color {
    /// Parses `#RRGGBB`. Returns `nil` for anything else.
    init?(boardHex hex: String?) {
        guard var text = hex?.trimmingCharacters(in: .whitespaces) else { return nil }
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        self.init(.sRGB,
                  red: Double((value >> 16) & 0xFF) / 255,
                  green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255)
    }
}

enum BoardPalette {
    struct Swatch: Identifiable {
        let name: String
        let hex: String
        var id: String { hex }
    }

    static let swatches: [Swatch] = [
        Swatch(name: "Red", hex: "#E5484D"),
        Swatch(name: "Orange", hex: "#F76B15"),
        Swatch(name: "Yellow", hex: "#E5B800"),
        Swatch(name: "Green", hex: "#30A46C"),
        Swatch(name: "Teal", hex: "#12A594"),
        Swatch(name: "Blue", hex: "#3E63DD"),
        Swatch(name: "Purple", hex: "#8E4EC6"),
        Swatch(name: "Pink", hex: "#D6409F")
    ]
}

enum BoardPriority {
    static func name(_ value: Int) -> String {
        switch value {
        case 1: "Low"
        case 2: "Medium"
        case 3: "High"
        default: "None"
        }
    }

    static func color(_ value: Int) -> Color {
        switch value {
        case 1: .green
        case 2: .orange
        case 3: .red
        default: .secondary
        }
    }
}
