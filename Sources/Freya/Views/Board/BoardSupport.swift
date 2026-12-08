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

/// Wraps its children onto new rows when they do not fit the width (chips, tokens).
struct FlowLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(width: bounds.width, subviews: subviews)
        for (index, origin) in result.origins.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (origins: [CGPoint], size: CGSize) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxX: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            maxX = max(maxX, x - spacing)
        }
        return (origins, CGSize(width: maxX, height: y + rowHeight))
    }
}

/// Small tinted pill used for labels and due dates.
struct BoardChip: View {
    let text: String
    var systemImage: String?
    var tint: Color = .accentColor
    var filled = false

    var body: some View {
        HStack(spacing: 3) {
            if let systemImage { Image(systemName: systemImage).imageScale(.small) }
            Text(text).lineLimit(1)
        }
        .font(.caption2.weight(.medium))
        .padding(.horizontal, 6).padding(.vertical, 2)
        .foregroundStyle(filled ? Color.white : tint)
        .background(filled ? tint : tint.opacity(0.16), in: Capsule())
    }
}

/// Due-date wording and urgency, shared by the card and the editor.
enum BoardDue {
    enum State { case overdue, today, upcoming }

    static func state(_ due: Date, isDone: Bool, now: Date = Date(), calendar: Calendar = .current) -> State {
        if calendar.isDate(due, inSameDayAs: now) { return .today }
        return due < now && !isDone ? .overdue : .upcoming
    }

    static func text(_ due: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(due, inSameDayAs: now) { return "Today" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(due, inSameDayAs: tomorrow) {
            return "Tomorrow"
        }
        return due.formatted(date: .abbreviated, time: .omitted)
    }
}

/// Thin rounded progress bar on a muted track.
struct BoardProgressBar: View {
    /// 0...1.
    let value: Double
    var tint: Color = .orange
    var height: CGFloat = 5

    var body: some View {
        Capsule()
            .fill(Color.primary.opacity(0.12))
            .frame(height: height)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule().fill(tint)
                        .frame(width: proxy.size.width * min(max(value, 0), 1))
                }
            }
            .animation(.easeOut(duration: 0.2), value: value)
    }
}
