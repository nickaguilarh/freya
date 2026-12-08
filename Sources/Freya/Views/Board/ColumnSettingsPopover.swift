import SwiftUI

/// Popover to rename a column, pick its color, mark it as done and set a WIP limit.
struct ColumnSettingsPopover: View {
    let column: BoardColumn
    let onRename: (String) -> Void
    let onColor: (String?) -> Void
    let onIsDone: (Bool) -> Void
    let onWIPLimit: (Int?) -> Void

    @State private var title: String
    @State private var hasLimit: Bool
    @State private var limit: Int

    init(column: BoardColumn,
         onRename: @escaping (String) -> Void,
         onColor: @escaping (String?) -> Void,
         onIsDone: @escaping (Bool) -> Void,
         onWIPLimit: @escaping (Int?) -> Void) {
        self.column = column
        self.onRename = onRename
        self.onColor = onColor
        self.onIsDone = onIsDone
        self.onWIPLimit = onWIPLimit
        _title = State(initialValue: column.title)
        _hasLimit = State(initialValue: column.wipLimit != nil)
        _limit = State(initialValue: column.wipLimit ?? 5)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Name", text: $title)
                .onSubmit(commitTitle)
                .accessibilityLabel("Column name")

            VStack(alignment: .leading, spacing: 6) {
                Text("Color").font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    swatch(name: "Default", hex: nil, color: .secondary)
                    ForEach(BoardPalette.swatches) { item in
                        swatch(name: item.name, hex: item.hex, color: Color(boardHex: item.hex) ?? .secondary)
                    }
                }
            }

            Toggle("Done column", isOn: Binding(get: { column.isDone }, set: onIsDone))
                .accessibilityHint("Cards in this column count as finished")

            HStack {
                Toggle("WIP limit", isOn: $hasLimit)
                    .onChange(of: hasLimit) { _, on in onWIPLimit(on ? limit : nil) }
                Spacer()
                if hasLimit {
                    Stepper(value: $limit, in: 1...99) { Text("\(limit)").monospacedDigit() }
                        .onChange(of: limit) { _, value in onWIPLimit(value) }
                        .accessibilityLabel("WIP limit")
                }
            }
        }
        .padding(14)
        .frame(width: 260)
        .onDisappear(perform: commitTitle)
    }

    private func commitTitle() {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, trimmed != column.title { onRename(trimmed) }
    }

    private func swatch(name: String, hex: String?, color: Color) -> some View {
        let selected = column.colorHex?.uppercased() == hex?.uppercased()
        return Button { onColor(hex) } label: {
            ZStack {
                Circle().fill(color.opacity(hex == nil ? 0.25 : 1))
                if selected { Image(systemName: "checkmark").font(.caption2.bold()).foregroundStyle(.white) }
            }
            .frame(width: 20, height: 20)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(name) color")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
