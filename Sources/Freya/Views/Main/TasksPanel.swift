import SwiftUI

/// The 208 px panel of the Tasks section: search, boards with progress and the saved views.
struct TasksPanel: View {
    @Bindable var board: BoardSession

    @State private var isAdding = false
    @State private var newTitle = ""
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
            ForEach(board.visibleBoards) { item in
                boardRow(item)
            }
            if board.isFiltering && board.visibleBoards.count < board.boards.count {
                Text("Boards without matches are hidden.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 8)
            }
            if isAdding { nameField }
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
        .background(Color(red: 0.137, green: 0.137, blue: 0.145))
        .overlay(alignment: .trailing) { Rectangle().fill(.white.opacity(0.08)).frame(width: 1) }
        .confirmationDialog("Delete this board?", isPresented: Binding(get: { deletingID != nil }, set: { if !$0 { deletingID = nil } })) {
            Button("Delete board and its cards", role: .destructive) {
                if let id = deletingID { Task { await board.deleteBoard(id: id) } }
                deletingID = nil
            }
        }
    }

    // MARK: Header and search

    private var header: some View {
        HStack {
            Text("Tasks").font(.system(size: 15, weight: .bold))
            Spacer()
            Button { startAdding() } label: {
                Image(systemName: "plus").frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("New board")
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
                    .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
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
        .background(searchFocused ? Color(red: 0.11, green: 0.11, blue: 0.118) : .white.opacity(0.06),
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
    }

    @ViewBuilder
    private func boardMenu(_ item: Board) -> some View {
        Button("Rename") { renameTitle = item.title; renamingID = item.id }
        Menu("Color") {
            ForEach(BoardPalette.swatches) { swatch in
                Button(swatch.name) { Task { await board.setBoardColor(id: item.id, hex: swatch.hex) } }
            }
            Divider()
            Button("Default") { Task { await board.setBoardColor(id: item.id, hex: nil) } }
        }
        Divider()
        Button("Delete…", role: .destructive) { deletingID = item.id }
            .disabled(board.boards.count < 2)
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
            .onExitCommand { isAdding = false }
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
        newTitle = ""
        isAdding = true
        nameFocused = true
    }

    private func commitAdd() {
        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        isAdding = false
        guard !title.isEmpty else { return }
        Task { await board.addBoard(title: title) }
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
            .foregroundStyle(isSelected ? Color.white : Color(white: 0.82))
            .padding(.horizontal, 8).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? .white.opacity(0.09) : (isHovering ? .white.opacity(0.05) : .clear),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
            .onHover { isHovering = $0 }
    }
}

private struct ProgressBar: View {
    let value: Double

    var body: some View {
        Capsule().fill(.white.opacity(0.09))
            .frame(width: 34, height: 4)
            .overlay(alignment: .leading) {
                Capsule().fill(Color(red: 0.19, green: 0.82, blue: 0.35))
                    .frame(width: 34 * min(max(value, 0), 1), height: 4)
            }
            .accessibilityLabel("Progress")
            .accessibilityValue("\(Int((value * 100).rounded())) percent")
    }
}
