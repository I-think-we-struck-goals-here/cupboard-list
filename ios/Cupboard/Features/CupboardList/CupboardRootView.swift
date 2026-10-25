import SwiftUI
import UIKit

struct CupboardRootView: View {
    @ObservedObject var model: CupboardViewModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var quantityEditor: QuantityEditorContext?
    @State private var quantityText = ""

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                CupboardTheme.background.ignoresSafeArea()
                content
            }
            .overlay(alignment: .bottom) { undoBanner }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(CupboardTheme.background, for: .navigationBar)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        model.showingActivity = true
                        Task { await model.loadActivity() }
                    } label: {
                        Image(systemName: "clock.arrow.circlepath")
                    }
                    .accessibilityLabel("Activity and recovery")
                    .accessibilityIdentifier("activity-button")

                    Button {
                        model.beginAdding()
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add cupboard item")
                    .accessibilityIdentifier("add-item-button")
                }
            }
            .searchable(text: $model.searchText, prompt: "Search items or categories")
            .sheet(item: $model.editor) { context in
                ItemEditorView(model: model, context: context)
            }
            .sheet(isPresented: $model.showingActivity) {
                ActivityView(model: model)
            }
            .sheet(isPresented: $model.showingSyncDetails) {
                SyncDetailsView(model: model)
            }
            .sheet(isPresented: $model.showingConflicts) {
                ConflictReviewView(model: model)
            }
            .sheet(item: $quantityEditor) { context in
                QuantityEditorView(
                    itemName: context.row.item.name,
                    quantityText: $quantityText,
                    save: {
                        guard let value = QuantityFormat.parse(quantityText) else { return }
                        quantityEditor = nil
                        Task { await model.setQuantity(context.row, value: value) }
                    },
                    cancel: { quantityEditor = nil }
                )
                .presentationDetents([.medium, .large])
            }
            .task {
                await model.start()
            }
            .task {
                await model.periodicSynchronise()
            }
            .task {
                await model.monitorConnectivity()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    Task { await model.synchronise() }
                } else if phase == .background {
                    Task { await model.synchronise() }
                }
            }
            .onChange(of: model.syncState) { _, state in
                announceSyncProblem(state)
            }
        }
        .tint(CupboardTheme.forest)
    }

    private var content: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if model.syncState.shouldShowBanner {
                    Button {
                        if case .needsAttention = model.syncState {
                            model.showingConflicts = true
                        } else {
                            model.showingSyncDetails = true
                        }
                    } label: {
                        SyncStatusView(state: model.syncState)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("sync-status")
                    .accessibilityHint(syncStatusHint)
                }

                FilterBar(options: model.filterOptions, selection: $model.selectedFilter)

                if case .loading = model.syncState {
                    ProgressView("Loading cupboard")
                        .frame(maxWidth: .infinity)
                        .padding(.top, 44)
                } else if model.filteredGroups.isEmpty {
                    ContentUnavailableView(
                        model.searchText.isEmpty ? "No cupboard items" : "No matches",
                        systemImage: model.searchText.isEmpty ? "cabinet" : "magnifyingglass",
                        description: Text(
                            model.searchText.isEmpty
                                ? "Add your first item with the plus button."
                                : "Try a different search or filter."
                        )
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.top, 44)
                } else {
                    ForEach(model.filteredGroups, id: \.category) { group in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(group.category)
                                .font(.headline)
                                .foregroundStyle(CupboardTheme.secondaryText)
                                .accessibilityAddTraits(.isHeader)

                            VStack(spacing: 0) {
                                ForEach(Array(group.items.enumerated()), id: \.element.id) { index, row in
                                    CupboardItemRow(
                                        row: row,
                                        decrease: { Task { await model.adjustQuantity(row, delta: -1_000) } },
                                        increase: { Task { await model.adjustQuantity(row, delta: 1_000) } },
                                        setQuantity: {
                                            quantityText = QuantityFormat.string(row.item.quantityMilliunits)
                                            quantityEditor = QuantityEditorContext(row: row)
                                        },
                                        edit: { model.beginEditing(row.item) }
                                    )
                                    if index < group.items.count - 1 {
                                        Divider().padding(.leading, 16)
                                    }
                                }
                            }
                            .cupboardCard()
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, model.undoItem == nil ? 28 : 100)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityIdentifier("cupboard-scroll")
    }

    private var syncStatusHint: String {
        if case .needsAttention = model.syncState {
            "Double-tap to review both versions."
        } else {
            "Double-tap for details and to retry."
        }
    }

    private func announceSyncProblem(_ state: SyncPresentationState) {
        guard UIAccessibility.isVoiceOverRunning else { return }
        let message: String?
        switch state {
        case .offline:
            message = "Cupboard is offline. Changes are saved and will retry."
        case let .failed(error, _):
            message = "Cupboard sync error. \(error)"
        case let .needsAttention(conflictCount, _):
            message = "Cupboard needs attention. \(conflictCount) conflicting changes to review."
        case .loading, .synced, .syncing:
            message = nil
        }
        if let message {
            UIAccessibility.post(notification: .announcement, argument: message)
        }
    }

    @ViewBuilder
    private var undoBanner: some View {
        if let undo = model.undoItem {
            HStack(spacing: 12) {
                Image(systemName: "trash")
                Text("Removed \(undo.item.name)")
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                Spacer(minLength: 4)
                Button("Undo") {
                    Task { await model.undoDelete() }
                }
                .font(.subheadline.bold())
                .accessibilityIdentifier("undo-delete-button")
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .frame(minHeight: 56)
            .background(CupboardTheme.forestFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(16)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .accessibilityElement(children: .contain)
        }
    }
}

private struct QuantityEditorContext: Identifiable {
    var row: ProjectedItem
    var id: String { row.id }
}

private struct QuantityEditorView: View {
    let itemName: String
    @Binding var quantityText: String
    let save: () -> Void
    let cancel: () -> Void
    @FocusState private var quantityIsFocused: Bool

    private var isValid: Bool {
        QuantityFormat.parse(quantityText) != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Quantity", text: $quantityText)
                        .keyboardType(.decimalPad)
                        .focused($quantityIsFocused)
                        .accessibilityIdentifier("quantity-field")
                } footer: {
                    Text("Use whole or decimal quantities, such as 1 or 0.5.")
                }
            }
            .navigationTitle("Set \(itemName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: cancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(!isValid)
                        .accessibilityIdentifier("save-quantity-button")
                }
            }
            .onAppear { quantityIsFocused = true }
        }
        .tint(CupboardTheme.forest)
    }
}
