import SwiftUI

struct MealPlannerView: View {
    @ObservedObject var model: MealPlannerViewModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            ZStack {
                CupboardTheme.background.ignoresSafeArea()
                ScrollView {
                    LazyVStack(spacing: 14) {
                        weekPicker
                        if let error = model.errorMessage {
                            errorBanner(error)
                        }
                        ForEach(model.days, id: \.self) { date in
                            dayCard(date)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 24)
                }
            }
            .navigationTitle("Meals")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(CupboardTheme.background, for: .navigationBar)
            .sheet(item: $model.editor) { context in
                MealEditorView(
                    context: context,
                    save: { updated in Task { await model.save(updated) } },
                    clear: { Task { await model.clear(context) } }
                )
            }
            .task { await model.start() }
            .task { await model.periodicSynchronise() }
            .task { await model.monitorConnectivity() }
            .refreshable { await model.synchronise() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active || phase == .background {
                    Task { await model.synchronise() }
                }
            }
        }
        .tint(CupboardTheme.forest)
    }

    private var weekPicker: some View {
        HStack {
            Button { model.moveWeek(-1) } label: {
                Image(systemName: "chevron.left")
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Previous week")

            Spacer()
            VStack(spacing: 2) {
                Text("Week of")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(CupboardTheme.secondaryText)
                Text(model.weekStart.formatted(.dateTime.day().month(.wide)))
                    .font(.headline)
                    .foregroundStyle(CupboardTheme.text)
            }
            Spacer()

            Button { model.moveWeek(1) } label: {
                Image(systemName: "chevron.right")
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Next week")
        }
        .padding(.horizontal, 4)
    }

    private func dayCard(_ date: Date) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(dayTitle(date))
                    .font(.title3.bold())
                Spacer()
                Text(date.formatted(.dateTime.day().month(.abbreviated)))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(CupboardTheme.secondaryText)
            }
            .foregroundStyle(CupboardTheme.text)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            Divider()
            mealRow(date, kind: .lunch)
            Divider().padding(.leading, 16)
            mealRow(date, kind: .dinner)
        }
        .cupboardCard()
    }

    private func mealRow(_ date: Date, kind: MealSlotKind) -> some View {
        let projected = model.meal(on: date, kind: kind)
        return HStack(spacing: 0) {
            Button {
                model.beginEditing(date: date, kind: kind)
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    Text(kind.title.uppercased())
                        .font(.caption.bold())
                        .foregroundStyle(CupboardTheme.secondaryText)
                        .frame(width: 56, alignment: .leading)
                        .padding(.top, 2)

                    if let projected {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(projected.meal.title)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(CupboardTheme.text)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            AudiencePills(audience: projected.meal.audience)
                        }
                    } else {
                        Text("Add meal")
                            .font(.body)
                            .foregroundStyle(CupboardTheme.secondaryText)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: projected == nil ? "plus" : "pencil")
                        .foregroundStyle(CupboardTheme.forest)
                        .padding(.top, 2)
                }
                .padding(16)
                .frame(maxWidth: .infinity, minHeight: 66, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityLabel(date: date, kind: kind, meal: projected?.meal))
            .accessibilityHint("Double tap to add or change this meal")

            if let meal = projected?.meal,
               let recipeURL = meal.recipeURL.flatMap(MealRecipeLink.normalized),
               let url = URL(string: recipeURL) {
                Button {
                    openURL(url)
                } label: {
                    Image(systemName: "link")
                        .font(.subheadline.bold())
                        .frame(width: 36, height: 36)
                        .background(CupboardTheme.forest.opacity(0.1), in: Circle())
                        .foregroundStyle(CupboardTheme.forest)
                }
                .padding(.trailing, 12)
                .accessibilityLabel("Open recipe for \(meal.title)")
                .accessibilityIdentifier("open-recipe-link")
            }
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
            Text(message)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("Dismiss") { Task { await model.dismissError() } }
                .font(.subheadline.bold())
        }
        .foregroundStyle(CupboardTheme.warning)
        .padding(14)
        .background(CupboardTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func dayTitle(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "Today" }
        return date.formatted(.dateTime.weekday(.wide))
    }

    private func accessibilityLabel(date: Date, kind: MealSlotKind, meal: MealPlan?) -> String {
        guard let meal else { return "\(dayTitle(date)) \(kind.title), not planned" }
        let linkDescription = meal.recipeURL == nil ? "" : ", recipe link available"
        return "\(dayTitle(date)) \(kind.title), \(meal.title), \(meal.audience.title)\(linkDescription)"
    }
}

private struct AudiencePills: View {
    let audience: MealAudience

    var body: some View {
        HStack(spacing: 5) {
            ForEach(audience.initials, id: \.self) { initial in
                Text(initial)
                    .font(.caption2.bold())
                    .foregroundStyle(.white)
                    .frame(width: 23, height: 23)
                    .background(CupboardTheme.forestFill, in: Circle())
                    .accessibilityHidden(true)
            }
            Text(audience.title)
                .font(.caption)
                .foregroundStyle(CupboardTheme.secondaryText)
        }
    }
}

private struct MealEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: MealEditorContext
    @State private var showsRecipeLink: Bool
    @FocusState private var titleFocused: Bool
    let save: (MealEditorContext) -> Void
    let clear: () -> Void

    init(context: MealEditorContext, save: @escaping (MealEditorContext) -> Void, clear: @escaping () -> Void) {
        _draft = State(initialValue: context)
        _showsRecipeLink = State(initialValue: !context.recipeURL.isEmpty)
        self.save = save
        self.clear = clear
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Meal") {
                    TextField("What are you having?", text: $draft.title, axis: .vertical)
                        .lineLimit(2...5)
                        .focused($titleFocused)
                        .textInputAutocapitalization(.sentences)
                        .accessibilityIdentifier("meal-title-field")
                    if showsRecipeLink {
                        TextField("Recipe link", text: $draft.recipeURL)
                            .keyboardType(.URL)
                            .textContentType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("recipe-link-field")
                        if !recipeLinkIsValid {
                            Text("Enter a website address, for example bbcgoodfood.com/recipes/…")
                                .font(.caption)
                                .foregroundStyle(CupboardTheme.warning)
                        }
                        Button("Remove recipe link", role: .destructive) {
                            draft.recipeURL = ""
                            showsRecipeLink = false
                        }
                    } else {
                        Button {
                            showsRecipeLink = true
                        } label: {
                            Label("Add recipe link", systemImage: "link.badge.plus")
                        }
                        .accessibilityIdentifier("add-recipe-link-button")
                    }
                }
                Section("Who is eating?") {
                    Picker("Who is eating?", selection: $draft.audience) {
                        ForEach(MealAudience.allCases, id: \.self) { audience in
                            Text(audience.title).tag(audience)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                if draft.baseRevision != nil {
                    Section {
                        Button("Clear this meal", role: .destructive) {
                            clear()
                            dismiss()
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("\(draft.kind.title) · \(draft.date.formatted(.dateTime.weekday(.wide)))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        save(draft)
                        dismiss()
                    }
                    .disabled(
                        draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                        !recipeLinkIsValid
                    )
                    .accessibilityIdentifier("save-meal-button")
                }
            }
            .onAppear { titleFocused = true }
        }
        .tint(CupboardTheme.forest)
    }

    private var recipeLinkIsValid: Bool {
        let trimmed = draft.recipeURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || MealRecipeLink.normalized(trimmed) != nil
    }
}
