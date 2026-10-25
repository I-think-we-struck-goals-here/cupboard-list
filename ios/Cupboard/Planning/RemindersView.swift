import SwiftUI

struct RemindersView: View {
    @ObservedObject var model: PlanningViewModel
    var isVisible: Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var person: PlanningPerson = .zac
    @State private var showsCompleted = false

    private var reminders: [PlanningRecord] {
        model.reminderRecords(for: person)
    }
    private var completed: [PlanningRecord] {
        reminders.filter { if case .reminder(let value) = $0.payload { value.completed } else { false } }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    Picker("Person", selection: $person) {
                        ForEach(PlanningPerson.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("reminder-person")
                    PlanningIssueView(model: model)
                    ForEach(ReminderPriority.allCases) { priority in
                        let group = reminders.filter {
                            if case .reminder(let value) = $0.payload { !value.completed && value.priority == priority } else { false }
                        }
                        if !group.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 7) {
                                    if priority == .high {
                                        Circle().fill(CupboardTheme.low).frame(width: 6, height: 6)
                                    }
                                    Text(priority.title)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(priority == .high ? CupboardTheme.low : CupboardTheme.secondaryText)
                                }
                                .padding(.leading, 3)
                                reminderGroup(group)
                            }
                        }
                    }
                    if reminders.count == completed.count {
                        Text("All done for now.")
                            .font(.subheadline)
                            .foregroundStyle(CupboardTheme.secondaryText)
                            .padding(.vertical, 30)
                    }
                    VStack(spacing: 9) {
                        Button { withAnimation(.easeInOut(duration: 0.15)) { showsCompleted.toggle() } } label: {
                            HStack(spacing: 7) {
                                Image(systemName: showsCompleted ? "chevron.down" : "chevron.right").font(.caption2.bold())
                                Text("Completed \(completed.count)").font(.footnote.weight(.medium))
                                Spacer()
                            }
                            .foregroundStyle(CupboardTheme.secondaryText)
                            .frame(minHeight: 36)
                        }
                        .accessibilityValue(showsCompleted ? "Expanded" : "Collapsed")
                        if showsCompleted && !completed.isEmpty { reminderGroup(completed) }
                    }
                }
                .padding(16)
                .padding(.bottom, 12)
            }
            .background(CupboardTheme.background)
            .navigationTitle("Reminders")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(CupboardTheme.background, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { model.beginReminder(person: person) } label: { Image(systemName: "plus") }
                        .accessibilityLabel("Add reminder")
                        .accessibilityIdentifier("add-reminder")
                }
            }
            .sheet(item: $model.reminderEditor) { ReminderEditorView(model: model, context: $0) }
            .sheet(isPresented: Binding(get: { isVisible && model.showsConflicts }, set: { model.showsConflicts = $0 })) {
                PlanningConflictView(model: model)
            }
            .task(id: isVisible && scenePhase == .active) {
                if isVisible && scenePhase == .active { await model.startVisible() }
            }
            .refreshable { await model.synchronise() }
        }
        .tint(CupboardTheme.forest)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private func reminderGroup(_ records: [PlanningRecord]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(records.enumerated()), id: \.element.id) { index, record in
                if index > 0 { Divider().padding(.leading, 52) }
                if case .reminder(let value) = record.payload {
                    HStack(spacing: 0) {
                        Button { Task { await model.toggleReminder(record) } } label: {
                            Image(systemName: value.completed ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 23, weight: .regular))
                                .foregroundStyle(value.completed ? CupboardTheme.forest : CupboardTheme.secondaryText.opacity(0.65))
                                .frame(width: 52, height: 54)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(value.completed ? "Reopen" : "Complete") \(value.title)")
                        Button { model.beginReminder(person: person, record: record) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(value.title)
                                    .font(.subheadline.weight(.medium))
                                    .strikethrough(value.completed)
                                    .foregroundStyle(value.completed ? CupboardTheme.secondaryText : CupboardTheme.text)
                                    .fixedSize(horizontal: false, vertical: true)
                                if value.shared || value.dueDate != nil {
                                    HStack(spacing: 7) {
                                        if value.shared {
                                            Text("Both")
                                                .font(.caption2.weight(.medium))
                                                .foregroundStyle(CupboardTheme.forest)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(CupboardTheme.forestLight, in: Capsule())
                                                .accessibilityHidden(true)
                                        }
                                        if let date = value.dueDate {
                                            Text(PlanningDay.short(date))
                                                .font(.caption)
                                                .foregroundStyle(!value.completed && date < model.today ? CupboardTheme.low : CupboardTheme.secondaryText)
                                        }
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
                            .padding(.vertical, 5)
                            .padding(.trailing, 14)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Edit \(value.title)\(value.shared ? ", for Both" : "")\(value.dueDate.map { ", due \(PlanningDay.short($0))" } ?? "")")
                    }
                }
            }
        }
        .cupboardCard()
    }
}

private struct ReminderEditorView: View {
    @ObservedObject var model: PlanningViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ReminderEditorContext
    @State private var hasDueDate: Bool
    @State private var dueDate: Date
    @State private var error: String?
    @State private var isSaving = false
    @State private var confirmsDelete = false

    init(model: PlanningViewModel, context: ReminderEditorContext) {
        self.model = model
        _draft = State(initialValue: context)
        _hasDueDate = State(initialValue: context.value.dueDate != nil)
        _dueDate = State(initialValue: PlanningDay.date(context.value.dueDate ?? model.today) ?? Date())
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What needs doing?", text: $draft.value.title, axis: .vertical)
                        .lineLimit(2...5)
                        .accessibilityIdentifier("reminder-title")
                } header: { Text("Reminder") }
                Section {
                    Picker("For", selection: $draft.value.assignee) {
                        ForEach(ReminderAssignee.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("reminder-assignee")
                } header: { Text("For") }
                Section {
                    Picker("Priority", selection: $draft.value.priority) {
                        ForEach(ReminderPriority.allCases) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented)
                } header: { Text("Priority") }
                Section {
                    Toggle("Due date", isOn: $hasDueDate)
                    if hasDueDate { DatePicker("Date", selection: $dueDate, displayedComponents: .date) }
                } footer: { Text("Due date only. No alerts.") }
                if draft.isExisting {
                    Section { Toggle("Completed", isOn: $draft.value.completed) }
                }
                PlanningFormError(message: error)
                if draft.isExisting {
                    Section { Button("Delete reminder", role: .destructive) { confirmsDelete = true } }
                }
            }
            .scrollContentBackground(.hidden)
            .background(CupboardTheme.background)
            .navigationTitle(draft.isExisting ? "Edit reminder" : "New reminder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { perform {
                        draft.value.dueDate = hasDueDate ? PlanningDay.key(dueDate) : nil
                        try await model.saveReminder(draft)
                    } }
                    .fontWeight(.semibold)
                    .disabled(isSaving || draft.value.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .confirmationDialog("Delete this reminder?", isPresented: $confirmsDelete, titleVisibility: .visible) {
                Button("Delete reminder", role: .destructive) { perform {
                    try await model.delete(id: draft.id, kind: .reminder, base: draft.baseRevision)
                } }
            }
        }
        .tint(CupboardTheme.forest)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .environment(\.timeZone, PlanningDay.calendar.timeZone)
        .interactiveDismissDisabled(isSaving)
    }
    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        isSaving = true
        Task {
            do { try await action(); dismiss() }
            catch { self.error = error.localizedDescription }
            isSaving = false
        }
    }
}
