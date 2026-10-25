import SwiftUI

struct ConflictReviewView: View {
    @ObservedObject var model: CupboardViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if model.conflicts.isEmpty {
                    ContentUnavailableView(
                        "All sorted",
                        systemImage: "checkmark.circle",
                        description: Text("There are no updates waiting for your choice.")
                    )
                } else {
                    ScrollView {
                        LazyVStack(spacing: 16) {
                            ForEach(model.conflicts) { conflict in
                                ConflictCard(model: model, conflict: conflict)
                            }
                        }
                        .padding(16)
                    }
                    .background(CupboardTheme.background)
                }
            }
            .navigationTitle("Review Updates")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private struct ConflictCard: View {
    @ObservedObject var model: CupboardViewModel
    let conflict: SyncConflictPresentation
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(conflict.reason, systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(CupboardTheme.warning)

            versions

            decisions
        }
        .padding(16)
        .cupboardCard()
    }

    @ViewBuilder
    private var versions: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 12) {
                version(title: "On this iPhone", item: conflict.localItem)
                version(title: "Shared version", item: conflict.sharedItem)
            }
        } else {
            HStack(alignment: .top, spacing: 12) {
                version(title: "On this iPhone", item: conflict.localItem)
                version(title: "Shared version", item: conflict.sharedItem)
            }
        }
    }

    @ViewBuilder
    private var decisions: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: 10) {
                decisionButtons
            }
        } else {
            HStack(spacing: 10) {
                decisionButtons
            }
        }
    }

    @ViewBuilder
    private var decisionButtons: some View {
        if conflict.canKeepLocal {
            Button("Use Shared") {
                Task { await model.resolveConflict(conflict, keepLocal: false) }
            }
            .buttonStyle(.bordered)
            .tint(CupboardTheme.secondaryText)
            .frame(maxWidth: .infinity, minHeight: 44)

            Button("Keep Mine") {
                Task { await model.resolveConflict(conflict, keepLocal: true) }
            }
            .buttonStyle(.borderedProminent)
            .tint(CupboardTheme.forest)
            .frame(maxWidth: .infinity, minHeight: 44)
        } else {
            Button("Use Shared") {
                    Task { await model.resolveConflict(conflict, keepLocal: false) }
            }
            .buttonStyle(.borderedProminent)
            .tint(CupboardTheme.forest)
            .frame(maxWidth: .infinity, minHeight: 44)
        }
    }

    private func version(title: String, item: CupboardItem?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.bold))
                .foregroundStyle(CupboardTheme.secondaryText)
            if let item {
                Text(item.name).font(.subheadline.weight(.semibold))
                Text("Quantity \(QuantityFormat.string(item.quantityMilliunits))")
                Text("Low at \(QuantityFormat.string(item.lowLevelMilliunits))")
                Text(item.category)
            } else {
                Text("Deleted").italic()
            }
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(CupboardTheme.background, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }
}
