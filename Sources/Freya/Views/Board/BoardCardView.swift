import SwiftUI

/// Everything a card can do from its own menu. Built by the column.
struct BoardCardActions {
    let edit: () -> Void
    let delete: () -> Void
    var share: (() -> Void)?
    let moveTo: (UUID) -> Void
    let setPriority: (Int) -> Void
    let moveUp: (() -> Void)?
    let moveDown: (() -> Void)?
}

/// One card in a column. Click to edit; drag to move; hover for quick actions; right-click for the full menu.
struct BoardCardView: View {
    let card: BoardCard
    let isDone: Bool
    /// Checklist progress 0...1, `nil` when the card has no items.
    var progress: Double?
    /// Columns of the board, for "Move to".
    let columns: [BoardColumn]
    let actions: BoardCardActions
    /// The next checklist item to do; ticking it right on the card marks it done.
    var nextItem: ChecklistItem?
    var onToggleItem: (UUID) -> Void = { _ in }
    /// The whole checklist, shown when the card is expanded.
    var items: [ChecklistItem] = []
    /// The card's newest events, read when the card is expanded.
    var loadHistory: (UUID) async -> [CardActivity] = { _ in [] }

    @State private var isHovering = false
    @State private var isExpanded = false
    @State private var history: [CardActivity] = []

    private static let shape = RoundedRectangle(cornerRadius: 12)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if card.priority > 0 { priorityPill }

            Text(card.title)
                .font(.callout.weight(.medium))
                .strikethrough(isDone, color: .secondary)
                .foregroundStyle(isDone ? .secondary : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, isHovering ? 44 : 0)
                .fixedSize(horizontal: false, vertical: true)

            if showsProgress { progressRow }

            if let nextItem, !isDone, !isExpanded { nextItemRow(nextItem) }

            if hasMeta { meta }

            if !card.labels.isEmpty {
                FlowLayout(spacing: 4) {
                    ForEach(card.labels, id: \.self) { BoardChip(text: $0) }
                }
            }

            if isExpanded { expandedDetails }
        }
        .padding(.vertical, 11).padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(isHovering ? 0.13 : 0.09), in: Self.shape)
        .overlay(alignment: .topTrailing) { if isHovering { quickActions } }
        .overlay(Self.shape.strokeBorder(Color.primary.opacity(isHovering ? 0.2 : 0.08)))
        .shadow(color: .black.opacity(isHovering ? 0.35 : 0.22), radius: isHovering ? 7 : 4, y: 2)
        .contentShape(Self.shape)
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .animation(.easeOut(duration: 0.18), value: isExpanded)
        .task(id: isExpanded) { if isExpanded { history = await loadHistory(card.id) } }
        .onTapGesture(perform: actions.edit)
        .contextMenu { BoardCardMenu(card: card, columns: columns, actions: actions) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
        .accessibilityHint("Opens the card editor")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Edit", actions.edit)
        .accessibilityAction(named: "Delete", actions.delete)
        .accessibilityAction(named: "Move up") { actions.moveUp?() }
        .accessibilityAction(named: "Move down") { actions.moveDown?() }
    }

    // MARK: Pieces

    private var meta: some View {
        HStack(spacing: 5) {
            if let due = card.dueDate { dueChip(due) }
            if !card.notes.isEmpty {
                Image(systemName: "text.alignleft")
                    .font(.caption2).foregroundStyle(.secondary)
                    .help(card.notes)
            }
            Spacer(minLength: 0)
        }
    }

    private var priorityPill: some View {
        let tint = BoardPriority.color(card.priority)
        return Text(BoardPriority.name(card.priority))
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 2)
            .foregroundStyle(tint)
            .background(tint.opacity(0.2), in: Capsule())
            .accessibilityHidden(true)
    }

    private var showsProgress: Bool { progress != nil || isDone }

    /// 0...1 shown on the bar: a card in a done column always reads as complete.
    private var shownProgress: Double { isDone ? 1 : (progress ?? 0) }

    private var progressRow: some View {
        let complete = shownProgress >= 1
        return VStack(spacing: 4) {
            HStack {
                Text("Progress").foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if isDone {
                    Text("Done").foregroundStyle(.green)
                } else {
                    Text("\(Int((shownProgress * 100).rounded()))%").foregroundStyle(.secondary)
                }
            }
            .font(.caption2.weight(.medium).monospacedDigit())
            BoardProgressBar(value: shownProgress, tint: complete ? .green : .orange)
        }
        .accessibilityHidden(true)
    }

    /// A checkbox and the text of the next item still to do. Its own button, so ticking never opens the editor.
    private func nextItemRow(_ item: ChecklistItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Button { onToggleItem(item.id) } label: {
                Image(systemName: "circle")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Mark as done")
            .accessibilityLabel("Mark \(item.text) as done")
            Text(item.text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func dueChip(_ due: Date) -> some View {
        let state = BoardDue.state(due, isDone: isDone)
        let tint: Color = switch state {
        case .overdue: .red
        case .today: .orange
        case .upcoming: .secondary
        }
        return BoardChip(text: BoardDue.text(due), systemImage: state == .overdue ? "exclamationmark.circle.fill" : "calendar",
                         tint: tint, filled: state == .today)
    }

    private var quickActions: some View {
        HStack(spacing: 0) {
            Button { isExpanded.toggle() } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isExpanded ? 180 : 0))
                    .frame(width: 20, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isExpanded ? "Collapse" : "Expand")
            .accessibilityLabel(isExpanded ? "Collapse card" : "Expand card")

            Menu {
                priorityPicker
            } label: {
                Image(systemName: card.priority > 0 ? "flag.fill" : "flag")
                    .foregroundStyle(card.priority > 0 ? BoardPriority.color(card.priority) : Color.secondary)
                    .frame(width: 20, height: 20).contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Change priority")
            .accessibilityLabel("Change priority")

            Menu {
                BoardCardMenu(card: card, columns: columns, actions: actions)
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 20, height: 20).contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("More actions")
            .accessibilityLabel("Card actions")
        }
        .padding(2)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
        .padding(4)
    }

    /// Full notes, the whole checklist and the latest changes. Taps inside it never open the editor.
    private var expandedDetails: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            if !card.notes.isEmpty {
                detailSection("Notes") {
                    Text(card.notes).font(.caption).foregroundStyle(.primary.opacity(0.85))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
            }
            if !items.isEmpty {
                detailSection("Checklist · \(items.filter(\.isDone).count)/\(items.count)") {
                    VStack(alignment: .leading, spacing: 3) { ForEach(items) { checklistRow($0) } }
                }
            }
            if !history.isEmpty {
                detailSection("Activity") {
                    VStack(alignment: .leading, spacing: 3) { ForEach(history.prefix(5)) { activityRow($0) } }
                }
            }
            HStack {
                Text("Created \(card.createdAt.formatted(date: .abbreviated, time: .omitted))")
                Spacer(minLength: 0)
                Button("Edit…", action: actions.edit).buttonStyle(.link)
            }
            .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.top, 2)
    }

    private func detailSection<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    private func checklistRow(_ item: ChecklistItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Button { onToggleItem(item.id) } label: {
                Image(systemName: item.isDone ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13))
                    .foregroundStyle(item.isDone ? Color.green : Color.secondary)
                    .frame(width: 18, height: 18).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.isDone ? "Mark \(item.text) as not done" : "Mark \(item.text) as done")
            Text(item.text).font(.caption)
                .strikethrough(item.isDone, color: .secondary)
                .foregroundStyle(item.isDone ? .secondary : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func activityRow(_ event: CardActivity) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(event.summary).lineLimit(1)
            Spacer(minLength: 4)
            Text(event.at.formatted(.relative(presentation: .named)))
        }
        .font(.caption2).foregroundStyle(.secondary)
        .help(event.at.formatted(date: .abbreviated, time: .standard))
    }

    private var priorityPicker: some View {
        Picker("Priority", selection: Binding(get: { card.priority }, set: actions.setPriority)) {
            ForEach(0...3, id: \.self) { Text(BoardPriority.name($0)).tag($0) }
        }
        .pickerStyle(.inline)
    }

    private var hasMeta: Bool { card.dueDate != nil || !card.notes.isEmpty }

    private var accessibilityText: String {
        var parts = [card.title]
        if card.priority > 0 { parts.append("\(BoardPriority.name(card.priority)) priority") }
        if isDone {
            parts.append("progress done")
        } else if let progress {
            parts.append("progress \(Int((progress * 100).rounded())) percent")
        }
        if let due = card.dueDate {
            let late = BoardDue.state(due, isDone: isDone) == .overdue ? "overdue, " : ""
            parts.append("\(late)due \(BoardDue.text(due))")
        }
        if !card.labels.isEmpty { parts.append("labels \(card.labels.joined(separator: ", "))") }
        if !card.notes.isEmpty { parts.append("has notes") }
        return parts.joined(separator: ", ")
    }
}

/// Full card menu, used as the context menu and behind the hover "more" button.
struct BoardCardMenu: View {
    let card: BoardCard
    let columns: [BoardColumn]
    let actions: BoardCardActions

    var body: some View {
        Button("Edit", systemImage: "pencil", action: actions.edit)
        Menu("Move to", systemImage: "arrow.right.square") {
            ForEach(columns.filter { $0.id != card.columnID }) { column in
                Button(column.title) { actions.moveTo(column.id) }
            }
        }
        .disabled(columns.count < 2)
        Menu("Priority", systemImage: "flag") {
            Picker("Priority", selection: Binding(get: { card.priority }, set: actions.setPriority)) {
                ForEach(0...3, id: \.self) { Text(BoardPriority.name($0)).tag($0) }
            }
            .pickerStyle(.inline)
        }
        Button("Move up", systemImage: "arrow.up") { actions.moveUp?() }.disabled(actions.moveUp == nil)
        Button("Move down", systemImage: "arrow.down") { actions.moveDown?() }.disabled(actions.moveDown == nil)
        if let share = actions.share {
            Divider()
            Button("Send to Slack", systemImage: "paperplane", action: share)
        }
        Divider()
        Button("Delete", systemImage: "trash", role: .destructive, action: actions.delete)
    }
}
