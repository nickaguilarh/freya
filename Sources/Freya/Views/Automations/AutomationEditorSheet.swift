import SwiftUI

/// Creates or edits an automation. Save stays disabled until the form has no form.issues.
struct AutomationEditorSheet: View {
    let isNew: Bool
    let session: AutomationSession
    let projects: ProjectSession
    let board: BoardSession
    @Environment(\.dismiss) private var dismiss

    @State private var form: AutomationForm
    @State private var confirmDiscard = false
    @State private var isTextExpanded = false
    /// What the untouched form builds, to tell whether anything was edited.
    private let original: Automation

    init(initial: Automation, isNew: Bool, session: AutomationSession, projects: ProjectSession, board: BoardSession) {
        self.isNew = isNew
        self.session = session
        self.projects = projects
        self.board = board
        _form = State(initialValue: AutomationForm(initial))
        original = AutomationForm(initial).built
    }

    var body: some View {
        Group {
            if isTextExpanded { expandedTextEditor } else { editorBody }
        }
        .frame(width: 520, height: 640)
        .background(Theme.window)
        .discardChangesConfirmation(isPresented: $confirmDiscard) { dismiss() }
    }

    /// The prompt or reminder text on the whole sheet, for long instructions. Esc or the icon goes back to the form.
    private var expandedTextEditor: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(form.actionKind == .reminder ? "Reminder text" : "Prompt").font(.title3.weight(.semibold))
                Spacer()
                Button { isTextExpanded = false } label: {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                }
                .buttonStyle(.borderless).keyboardShortcut(.cancelAction)
                .help("Back to the form (Esc)").accessibilityLabel("Collapse editor")
            }
            .padding(.horizontal, 22).padding(.vertical, 14)
            .background(Theme.panel)
            Divider()
            TextEditor(text: $form.text)
                .font(.system(size: 13)).scrollContentBackground(.hidden).padding(10)
                .background(Theme.field, in: RoundedRectangle(cornerRadius: 8))
                .padding(14)
                .accessibilityLabel(form.actionKind == .reminder ? "Reminder text" : "Prompt")
        }
    }

    private var editorBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    TextField("Title", text: $form.base.title)
                        .textFieldStyle(.roundedBorder).controlSize(.large)
                        .accessibilityLabel("Title")
                    scheduleSection
                    actionSection
                    deliverySection
                    contextSection
                    shortcutSection
                }
                // Room on every side so the focus ring of the first field is never clipped.
                .padding(.horizontal, 22).padding(.vertical, 18)
            }
            Divider()
            footer
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(isNew ? "New automation" : "Edit automation").font(.title3.weight(.semibold))
            Text("Runs on a schedule and delivers the result where you choose.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 22).padding(.vertical, 14)
        .background(Theme.panel)
    }

    // MARK: Sections

    private var scheduleSection: some View {
        group("When") {
            Picker("Schedule", selection: $form.scheduleKind) {
                ForEach(AutomationForm.ScheduleKind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().accessibilityLabel("Schedule")
            switch form.scheduleKind {
            case .manual:
                note("Runs only when you press Run now, or when an AI tool calls it.")
            case .once:
                DatePicker("Date", selection: $form.onceDate).accessibilityLabel("Run date and time")
            case .daily:
                HStack(spacing: 6) {
                    ForEach(AutomationScheduleDescription.weekdayOrder, id: \.self) { day in
                        weekdayChip(day)
                    }
                }
                DatePicker("Time", selection: $form.time, displayedComponents: .hourAndMinute)
                    .accessibilityLabel("Time of day")
                note(form.weekdays.isEmpty ? "No day selected: runs every day." : "")
            }
        }
    }

    private func weekdayChip(_ day: Int) -> some View {
        let selected = form.weekdays.contains(day)
        return Button {
            if selected { form.weekdays.remove(day) } else { form.weekdays.insert(day) }
        } label: {
            Text(AutomationScheduleDescription.shortName(ofWeekday: day))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(selected ? Color.white : Color.secondary)
                .frame(width: 44, height: 24)
                .background(selected ? Color.accentColor : Theme.strong, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(AutomationScheduleDescription.shortName(ofWeekday: day))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var actionSection: some View {
        group("What") {
            Picker("Action", selection: $form.actionKind) {
                ForEach(AutomationForm.ActionKind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().accessibilityLabel("Action")
            switch form.actionKind {
            case .reminder, .prompt:
                TextEditor(text: $form.text)
                    .font(.system(size: 12)).frame(height: 100)
                    .scrollContentBackground(.hidden).padding(6)
                    .background(Theme.field, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(alignment: .topTrailing) {
                        Button { isTextExpanded = true } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                            .buttonStyle(.borderless).padding(8)
                            .help("Expand the editor").accessibilityLabel("Expand editor")
                    }
                    .accessibilityLabel(form.actionKind == .reminder ? "Reminder text" : "Prompt")
            case .tool:
                TextField("Tool name", text: $form.toolName)
                    .textFieldStyle(.roundedBorder).accessibilityLabel("Tool name")
                TextEditor(text: $form.toolArguments)
                    .font(.system(size: 12, design: .monospaced)).frame(height: 70)
                    .scrollContentBackground(.hidden).padding(6)
                    .background(Theme.field, in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityLabel("Arguments as JSON")
                note("Arguments as a JSON object, for example {\"query\": \"open\"}.")
            }
            if form.actionKind == .prompt {
                Picker("Tools", selection: toolModeBinding) {
                    Text("Read-only (recommended)").tag(ToolMode.readOnly)
                    Text("All tools").tag(ToolMode.all)
                    Text("Custom…").tag(ToolMode.custom)
                }
                .accessibilityLabel("Tool policy")
                if form.base.toolPolicy == .all {
                    Label("Unattended runs may change data: create, move or delete cards, post to Slack and more.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                }
                if form.base.allowedTools != nil { toolChecklist }
            }
        }
    }

    private enum ToolMode { case readOnly, all, custom }

    private var toolModeBinding: Binding<ToolMode> {
        Binding(get: {
            if form.base.allowedTools != nil { return .custom }
            return form.base.toolPolicy == .all ? .all : .readOnly
        }, set: { mode in
            switch mode {
            case .readOnly, .all:
                form.base.allowedTools = nil
                form.base.toolPolicy = mode == .all ? .all : .readOnly
            case .custom:
                guard form.base.allowedTools == nil else { return }
                // Start from what the current policy allows.
                let filtered = PolicyFilteredTools(ToolListOnly(session.availableTools), policy: form.base.toolPolicy)
                form.base.allowedTools = filtered.tools.map(\.name)
            }
        })
    }

    private var toolChecklist: some View {
        let groups = Dictionary(grouping: session.availableTools, by: { Self.groupName(of: $0.name) })
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Only the checked tools are available. Tools marked ⚠ change data.", systemImage: "checklist")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Select all") { form.base.allowedTools = session.availableTools.map(\.name) }
                    .disabled(form.base.allowedTools?.count == session.availableTools.count)
                Button("Clear all") { form.base.allowedTools = [] }
                    .disabled(form.base.allowedTools?.isEmpty ?? true)
            }
            .buttonStyle(.borderless).font(.caption)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(groups.keys.sorted(), id: \.self) { key in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(key.capitalized).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                Spacer()
                                Button("Select") { setGroup(groups[key] ?? [], on: true) }
                                Button("Clear") { setGroup(groups[key] ?? [], on: false) }
                            }
                            .buttonStyle(.borderless).font(.caption)
                            ForEach((groups[key] ?? []).sorted { $0.name < $1.name }, id: \.name) { tool in
                                Toggle(isOn: toolBinding(tool.name)) {
                                    Text(tool.readOnly ? tool.name : "⚠ \(tool.name)").font(.system(size: 11, design: .monospaced))
                                }
                                .toggleStyle(.checkbox)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 200)
            .padding(8)
            .background(Theme.field, in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func setGroup(_ tools: [AIToolSpec], on: Bool) {
        let names = Set(tools.map(\.name))
        var list = (form.base.allowedTools ?? []).filter { !names.contains($0) }
        if on { list += tools.map(\.name) }
        form.base.allowedTools = list
    }

    private func toolBinding(_ name: String) -> Binding<Bool> {
        Binding(get: { form.base.allowedTools?.contains(name) ?? false },
                set: { on in
                    var list = form.base.allowedTools ?? []
                    list.removeAll { $0 == name }
                    if on { list.append(name) }
                    form.base.allowedTools = list
                })
    }

    /// `slack__read` -> `slack`, `board_add_card` -> `board`.
    private static func groupName(of tool: String) -> String {
        if let range = tool.range(of: "__") { return String(tool[..<range.lowerBound]) }
        return tool.split(separator: "_").first.map(String.init) ?? tool
    }

    private var deliverySection: some View {
        group("Deliver the result") {
            Toggle("Notification", isOn: $form.notify)
            Toggle("Slack", isOn: $form.slack)
            if form.slack {
                TextField("Channel (optional, uses the project's or the default)", text: $form.slackChannel)
                    .textFieldStyle(.roundedBorder).accessibilityLabel("Slack channel")
            }
            Toggle("Create a card", isOn: cardEnabled)
                .help("Adds the result as a new card on a board, one per run")
            if form.cardColumn != nil {
                Picker("Column", selection: $form.cardColumn) {
                    ForEach(board.allColumns) { column in
                        Text("\(board.path(of: column.boardID)) › \(column.title)").tag(UUID?.some(column.id))
                    }
                }
                .accessibilityLabel("Card column")
            }
            Toggle("Add to chat history", isOn: $form.chat)
        }
    }

    private var cardEnabled: Binding<Bool> {
        Binding(get: { form.cardColumn != nil },
                set: { form.cardColumn = $0 ? (form.cardColumn ?? board.allColumns.first?.id) : nil })
    }

    private var contextSection: some View {
        group("Project") {
            Picker("Project", selection: $form.base.projectID) {
                Text("None").tag(UUID?.none)
                ForEach(projects.tree, id: \.project.id) { entry in
                    Text(projects.path(of: entry.project.id)).tag(UUID?.some(entry.project.id))
                }
            }
            .labelsHidden().accessibilityLabel("Project")
            note("Gives the run the project's repositories, Slack channel and board; a sub-project uses its parent's when it has none.")
        }
    }

    private var shortcutSection: some View {
        group("Shortcut") {
            TextField("Shortcut name (optional)", text: $form.shortcut)
                .textFieldStyle(.roundedBorder).accessibilityLabel("Shortcut name")
            note(form.shortcut.isEmpty
                 ? "Give it a name to expose this automation to AI clients as an MCP tool."
                 : "Becomes the MCP tool shortcut_\(shortcutSlug).")
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(form.issues, id: \.self) { Text($0).font(.caption).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { requestClose() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction).disabled(!form.issues.isEmpty)
            }
        }
        .padding(14)
        .background(Theme.panel)
    }

    private func requestClose() {
        if form.built == original { dismiss() } else { confirmDiscard = true }
    }

    private var shortcutSlug: String { AutomationScheduleDescription.sanitizedShortcutName(form.shortcut) }

    private func save() {
        let result = form.built
        let creating = isNew
        Task { if creating { await session.add(result) } else { await session.update(result) } }
        dismiss()
    }

    // MARK: Helpers

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).textCase(.uppercase)
            content()
        }
        .cardStyle()
    }

    @ViewBuilder
    private func note(_ text: String) -> some View {
        if !text.isEmpty { Text(text).font(.caption).foregroundStyle(.secondary) }
    }

}
