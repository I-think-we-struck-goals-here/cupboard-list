import SwiftUI

struct ItemEditorView: View {
    @ObservedObject var model: CupboardViewModel
    let context: ItemEditorContext

    @Environment(\.dismiss) private var dismiss
    @State private var draft: EditableItem
    @State private var errorMessage: String?
    @State private var showingDeleteConfirmation = false
    @FocusState private var focusedField: Field?

    init(model: CupboardViewModel, context: ItemEditorContext) {
        self.model = model
        self.context = context
        switch context {
        case let .add(draft), let .edit(_, draft):
            _draft = State(initialValue: draft)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Item") {
                    TextField("Name", text: $draft.name)
                        .textInputAutocapitalization(.sentences)
                        .focused($focusedField, equals: .name)
                        .accessibilityIdentifier("item-name-field")
                }

                Section("Stock levels") {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Current quantity")
                            .font(.subheadline.weight(.semibold))
                        Text("How much you have now.")
                            .font(.caption)
                            .foregroundStyle(CupboardTheme.secondaryText)
                        TextField("Quantity", text: $draft.quantityText)
                            .keyboardType(.decimalPad)
                            .focused($focusedField, equals: .quantity)
                            .accessibilityLabel("Current quantity")
                            .accessibilityHint("How much you have now")
                            .accessibilityIdentifier("item-quantity-field")
                    }
                    .padding(.vertical, 3)

                    VStack(alignment: .leading, spacing: 5) {
                        Text("Running-low threshold")
                            .font(.subheadline.weight(.semibold))
                        Text("The item is marked Running low at this quantity or below.")
                            .font(.caption)
                            .foregroundStyle(CupboardTheme.secondaryText)
                        TextField("Running low at", text: $draft.lowLevelText)
                            .keyboardType(.numbersAndPunctuation)
                            .focused($focusedField, equals: .lowLevel)
                            .accessibilityLabel("Running-low threshold")
                            .accessibilityHint("The item is marked Running low at this quantity or below")
                            .accessibilityIdentifier("item-low-level-field")
                    }
                    .padding(.vertical, 3)
                }

                Section("Category") {
                    TextField("Category", text: $draft.category)
                        .textInputAutocapitalization(.words)
                        .focused($focusedField, equals: .category)
                        .accessibilityIdentifier("item-category-field")

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(model.categories, id: \.self) { category in
                                Button(category) {
                                    draft.category = category
                                }
                                .buttonStyle(.bordered)
                                .tint(draft.category == category ? CupboardTheme.forest : CupboardTheme.secondaryText)
                            }
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 0))
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.circle.fill")
                            .foregroundStyle(CupboardTheme.low)
                            .accessibilityIdentifier("editor-error")
                    }
                }

                if case let .edit(original, _) = context {
                    Section {
                        Button(role: .destructive) {
                            showingDeleteConfirmation = true
                        } label: {
                            Label("Delete \(original.name)", systemImage: "trash")
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                        .accessibilityIdentifier("delete-item-button")
                    } footer: {
                        Text("Deleted items remain recoverable from Activity.")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(CupboardTheme.background)
            .navigationTitle(isAdding ? "Add Item" : "Edit Item")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        save()
                    }
                    .fontWeight(.semibold)
                    .disabled(!isValid)
                    .accessibilityIdentifier("save-item-button")
                }
            }
            .confirmationDialog(
                "Delete this item?",
                isPresented: $showingDeleteConfirmation,
                titleVisibility: .visible
            ) {
                Button("Delete Item", role: .destructive) {
                    if case let .edit(original, _) = context {
                        Task {
                            await model.deleteItem(original)
                            dismiss()
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("It will disappear from the list, but can be restored from Activity.")
            }
            .onAppear {
                if isAdding { focusedField = .name }
            }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(hasUnsavedChanges)
    }

    private var isAdding: Bool {
        if case .add = context { true } else { false }
    }

    private var isValid: Bool {
        !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !draft.category.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            QuantityFormat.parse(draft.quantityText) != nil &&
            QuantityFormat.parse(draft.lowLevelText) != nil
    }

    private var hasUnsavedChanges: Bool {
        switch context {
        case let .add(initial), let .edit(_, initial):
            draft != initial
        }
    }

    private func save() {
        Task {
            do {
                switch context {
                case .add:
                    try await model.addItem(draft)
                case let .edit(original, _):
                    try await model.editItem(original: original, draft: draft)
                }
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private enum Field {
        case name
        case quantity
        case lowLevel
        case category
    }
}
