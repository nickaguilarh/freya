import SwiftUI

/// One card in a column. Click to edit; drag to move.
struct BoardCardView: View {
    let card: BoardCard
    let isDone: Bool
    let onEdit: () -> Void
    let onDelete: () -> Void
    /// Shown in the context menu only when set.
    var onShare: (() -> Void)?

    private static let shape = RoundedRectangle(cornerRadius: 8)

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(card.title)
                .font(.callout.weight(.medium))
                .strikethrough(isDone, color: .secondary)
                .foregroundStyle(isDone ? .secondary : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)

            if !card.notes.isEmpty {
                Text(card.notes)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            if hasMeta {
                HStack(spacing: 6) {
                    if card.priority > 0 {
                        Label(BoardPriority.name(card.priority), systemImage: "flag.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(BoardPriority.color(card.priority))
                    }
                    if let due = card.dueDate {
                        Label(due.formatted(date: .abbreviated, time: .omitted), systemImage: "calendar")
                            .font(.caption2)
                            .foregroundStyle(isOverdue(due) ? Color.red : Color.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .labelStyle(.titleAndIcon)
            }

            if !card.labels.isEmpty {
                HStack(spacing: 4) {
                    ForEach(card.labels, id: \.self) { label in
                        Text(label)
                            .font(.caption2)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .foregroundStyle(Color.accentColor)
                            .background(Color.accentColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
        }
        .padding(.vertical, 8).padding(.leading, 12).padding(.trailing, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.07))
        .overlay(alignment: .leading) {
            Rectangle().fill(stripe).frame(width: 3)
        }
        .clipShape(Self.shape)
        .contentShape(Self.shape)
        .onTapGesture(perform: onEdit)
        .contextMenu {
            Button("Edit", systemImage: "pencil", action: onEdit)
            if let onShare {
                Button("Send to Slack", systemImage: "paperplane", action: onShare)
            }
            Button("Delete", systemImage: "trash", role: .destructive, action: onDelete)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
        .accessibilityHint("Opens the card editor")
        .accessibilityAddTraits(.isButton)
    }

    private var stripe: Color { card.priority > 0 ? BoardPriority.color(card.priority) : .clear }

    private var hasMeta: Bool { card.priority > 0 || card.dueDate != nil }

    private func isOverdue(_ due: Date) -> Bool { !isDone && due < Date() }

    private var accessibilityText: String {
        var parts = [card.title]
        if card.priority > 0 { parts.append("\(BoardPriority.name(card.priority)) priority") }
        if let due = card.dueDate { parts.append("due \(due.formatted(date: .abbreviated, time: .omitted))") }
        if !card.labels.isEmpty { parts.append("labels \(card.labels.joined(separator: ", "))") }
        return parts.joined(separator: ", ")
    }
}
