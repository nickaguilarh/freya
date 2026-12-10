import SwiftUI

/// The 208 px panel of the Tasks section: search, boards with progress and the saved views.
struct TasksPanel: View {
    @Bindable var board: BoardSession
    let transfer: BoardTransferSession

    @State private var isAdding = false
    @State private var newTitle = ""
    @State private var addingParent: UUID?
    @State private var dropTarget: UUID?
    @State private var renamingID: UUID?
    @State private var renameTitle = ""
    @State private var deletingID: UUID?
    @FocusState private var searchFocused: Bool
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            header
            searchField
            group("Boards")
                .dropDestination(for: String.self) { ids, _ in drop(ids, onto: nil) } isTargeted: { _ in }
            ForEach(shownBoards) { item in
                boardRow(item)
                if isAdding && addingParent == item.id { nameField.padding(.leading, indent(of: item) + 18) }
            }
            if board.isFiltering && board.visibleBoards.count < board.boards.count {
                Text("Boards without matches are hidden.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 8)
            }
            if isAdding && addingParent == nil { nameField }
            addRow
            group("Views")
            ForEach(BoardLens.allCases.filter { $0 != .all }) { lens in
                lensRow(lens)
            }
            Spacer(minLength: 0)
            // Hidden: ⌘F focuses the search field.
            Button("Search") { searchFocused = true }
                .keyboardShortcut("f")
                .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
        }
        .padding(.top, 44)
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
        .frame(width: 208)
        .frame(maxHeight: .infinity)
        .background(Theme.panel)
        .overlay(alignment: .trailing) { Rectangle().fill(Theme.hairline).frame(width: 1) }
        .confirmationDialog("Delete this board?", isPresented: Binding(get: { deletingID != nil }, set: { if !$0 { deletingID = nil } }),
                            presenting: deletingID) { id in
            Button(deleteLabel(id), role: .destructive) {
                Task { await board.deleteBoard(id: id) }
                deletingID = nil
            }
            .keyboardShortcut(.defaultAction)
        } message: { id in
            Text(deleteMessage(id))
        }
    }

    // MARK: Tree

    /// The visible boards in tree order, without the ones hidden under a collapsed parent (a search shows every match).
    private var shownBoards: [Board] {
        board.visibleBoards.filter { item in
            board.isFiltering || !board.ancestry(of: item.id).dropLast().contains { board.collapsedBoardIDs.contains($0.id) }
        }
    }

    private func indent(of item: Board) -> CGFloat { CGFloat(board.depth(of: item.id) - 1) * 14 }

    private func hasChildren(_ item: Board) -> Bool { !board.children(of: item.id).isEmpty }

    private func toggle(_ id: UUID) {
        if board.collapsedBoardIDs.contains(id) { board.collapsedBoardIDs.remove(id) } else { board.collapsedBoardIDs.insert(id) }
    }

    private func deleteLabel(_ id: UUID) -> String {
        board.deletionImpact(of: id).boards > 1 ? "Delete board, sub-boards and cards" : "Delete board and its cards"
    }

    private func deleteMessage(_ id: UUID) -> String {
        let impact = board.deletionImpact(of: id)
        let subs = impact.boards - 1
        var parts = ["\(impact.cards) \(impact.cards == 1 ? "card" : "cards")", "\(impact.columns) \(impact.columns == 1 ? "column" : "columns")"]
        if subs > 0 { parts.insert("\(subs) \(subs == 1 ? "sub-board" : "sub-boards")", at: 0) }
        return "This permanently deletes \(parts.joined(separator: ", ")). It cannot be undone."
    }

    private func startAddingSub(to parent: UUID) {
        board.collapsedBoardIDs.remove(parent)
        addingParent = parent
        newTitle = ""
        isAdding = true
        nameFocused = true
    }

    private func drop(_ ids: [String], onto parent: UUID?) -> Bool {
        guard let text = ids.first, let id = UUID(uuidString: text), board.canSetParent(id: id, to: parent) else { return false }
        if let parent { board.collapsedBoardIDs.remove(parent) }
        Task { await board.setParent(id: id, to: parent) }
        return true
    }

    // MARK: Header and search

    private var header: some View {
        HStack {
            Text("Tasks").font(.system(size: 15, weight: .bold))
            Spacer()
            Menu {
                Button("Import board…") { Task { await transfer.importBoard() } }
            } label: {
                Image(systemName: "ellipsis").frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .foregroundStyle(.secondary)
            .help("Boards menu")
            .accessibilityLabel("Boards menu")
            Button { startAdding() } label: {
                Image(systemName: "plus").frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .keyboardShortcut("n", modifiers: [.command, .shift])
            .help("New board (⇧⌘N)")
            .accessibilityLabel("New board")
        }
        .padding(.horizontal, 4)
        .padding(.bottom, 8)
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").font(.system(size: 12))
            TextField("Search tasks", text: $board.query)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .focused($searchFocused)
                .onExitCommand { board.query = ""; searchFocused = false }
            if board.query.isEmpty {
                Text("⌘F").font(.system(size: 10, design: .monospaced))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Theme.fill, in: RoundedRectangle(cornerRadius: 4))
            } else {
                Button { board.query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .foregroundStyle(searchFocused ? Color.primary : Color.secondary)
        .padding(.horizontal, 9).padding(.vertical, 6)
        .background(searchFocused ? Theme.window : Theme.field,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(searchFocused ? Color.accentColor : .clear, lineWidth: 1))
        .padding(.bottom, 4)
    }

    private func group(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: 10)).tracking(0.6)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6).padding(.top, 11).padding(.bottom, 3)
    }

    // MARK: Boards

    @ViewBuilder
    private func boardRow(_ item: Board) -> some View {
        let isSelected = item.id == board.selectedBoardID
        if renamingID == item.id {
            TextField("Board name", text: $renameTitle)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12.5))
                .focused($nameFocused)
                .onSubmit { commitRename(item.id) }
                .onExitCommand { renamingID = nil }
                .onAppear { nameFocused = true }
        } else {
            HStack(spacing: 0) {
                disclosure(item)
            Button { board.selectBoard(id: item.id) } label: {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(Color(boardHex: item.colorHex) ?? .accentColor)
                        .frame(width: 8, height: 8)
                    Text(item.title).lineLimit(1)
                    Spacer(minLength: 4)
                    if board.isFiltering {
                        Text("\(board.matchCount(forBoard: item.id))")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    } else {
                        ProgressBar(value: board.progress(for: item.id))
                    }
                }
                .modifier(PanelRow(isSelected: isSelected))
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .contextMenu { boardMenu(item) }
            }
            .padding(.leading, indent(of: item))
            .background(dropTarget == item.id ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .draggable(item.id.uuidString)
            .dropDestination(for: String.self) { ids, _ in drop(ids, onto: item.id) } isTargeted: { dropTarget = $0 ? item.id : nil }
        }
    }

    @ViewBuilder
    private func disclosure(_ item: Board) -> some View {
        if hasChildren(item) {
            let collapsed = board.collapsedBoardIDs.contains(item.id)
            Button { toggle(item.id) } label: {
                Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                    .frame(width: 18, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(collapsed ? "Expand \(item.title)" : "Collapse \(item.title)")
        } else {
            Color.clear.frame(width: 18, height: 24)
        }
    }

    @ViewBuilder
    private func boardMenu(_ item: Board) -> some View {
        Button("Rename") { renameTitle = item.title; renamingID = item.id }
        Button("New sub-board") { startAddingSub(to: item.id) }
            .disabled(!board.canAddBoard(under: item.id))
        Menu("Move to") {
            Button("Top level") { Task { await board.setParent(id: item.id, to: nil) } }
                .disabled(item.parentID == nil || !board.canSetParent(id: item.id, to: nil))
            ForEach(board.boards.filter { $0.id != item.id && $0.id != item.parentID && board.canSetParent(id: item.id, to: $0.id) }) { target in
                Button(board.path(of: target.id)) { Task { await board.setParent(id: item.id, to: target.id) } }
            }
        }
        Menu("Color") {
            ForEach(BoardPalette.swatches) { swatch in
                Button(swatch.name) { Task { await board.setBoardColor(id: item.id, hex: swatch.hex) } }
            }
            Divider()
            Button("Default") { Task { await board.setBoardColor(id: item.id, hex: nil) } }
        }
        Divider()
        Button("Export as Markdown…") { Task { await transfer.exportBoard(id: item.id, format: .markdown) } }
        Button("Export as JSON…") { Task { await transfer.exportBoard(id: item.id, format: .json) } }
        Button("Import board…") { Task { await transfer.importBoard() } }
        Divider()
        Button("Delete…", role: .destructive) { deletingID = item.id }
            .disabled(board.boards.count <= board.deletionImpact(of: item.id).boards)
    }

    private func commitRename(_ id: UUID) {
        let title = renameTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        renamingID = nil
        guard !title.isEmpty else { return }
        Task { await board.renameBoard(id: id, title: title) }
    }

    private var nameField: some View {
        TextField("Board name", text: $newTitle)
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 12.5))
            .focused($nameFocused)
            .onSubmit { commitAdd() }
            .onExitCommand { isAdding = false; addingParent = nil }
    }

    private var addRow: some View {
        Button { startAdding() } label: {
            HStack(spacing: 8) {
                Image(systemName: "plus").font(.system(size: 11))
                Text("New board")
                Spacer()
            }
            .foregroundStyle(.secondary)
            .modifier(PanelRow(isSelected: false))
        }
        .buttonStyle(.plain)
    }

    private func startAdding() {
        addingParent = nil
        newTitle = ""
        isAdding = true
        nameFocused = true
    }

    private func commitAdd() {
        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let parent = addingParent
        isAdding = false
        addingParent = nil
        guard !title.isEmpty else { return }
        Task { await board.addBoard(title: title, parent: parent) }
    }

    // MARK: Views

    private func lensRow(_ lens: BoardLens) -> some View {
        let isSelected = board.lens == lens
        let count = board.lensCount(lens)
        return Button { board.lens = isSelected ? .all : lens } label: {
            HStack(spacing: 8) {
                Image(systemName: Self.symbol(for: lens)).font(.system(size: 12)).frame(width: 16)
                Text(Self.title(for: lens)).lineLimit(1)
                Spacer(minLength: 4)
                Text("\(count)")
                    .font(.system(size: 11))
                    .foregroundStyle(lens == .overdue && count > 0 ? Color(red: 1, green: 0.27, blue: 0.23) : .secondary)
            }
            .modifier(PanelRow(isSelected: isSelected))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private static func title(for lens: BoardLens) -> String {
        switch lens {
        case .all: "All"
        case .today: "Today"
        case .thisWeek: "This week"
        case .overdue: "Overdue"
        }
    }

    private static func symbol(for lens: BoardLens) -> String {
        switch lens {
        case .all: "tray.full"
        case .today: "sun.max"
        case .thisWeek: "calendar"
        case .overdue: "exclamationmark.circle"
        }
    }
}

/// Shared look of the panel rows: 12.5 pt text, radius 8, a lighter fill when selected.
private struct PanelRow: ViewModifier {
    let isSelected: Bool
    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
            .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.8))
            .padding(.horizontal, 8).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? Theme.strong : (isHovering ? Theme.subtle : .clear),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
            .onHover { isHovering = $0 }
    }
}

private struct ProgressBar: View {
    let value: Double

    var body: some View {
        Capsule().fill(Theme.strong)
            .frame(width: 34, height: 4)
            .overlay(alignment: .leading) {
                Capsule().fill(Color(red: 0.19, green: 0.82, blue: 0.35))
                    .frame(width: 34 * min(max(value, 0), 1), height: 4)
            }
            .accessibilityLabel("Progress")
            .accessibilityValue("\(Int((value * 100).rounded())) percent")
    }
}
