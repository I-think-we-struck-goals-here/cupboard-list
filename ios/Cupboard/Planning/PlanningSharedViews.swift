import SwiftUI

struct PlanningIssueView: View {
    @ObservedObject var model: PlanningViewModel
    var body: some View {
        if !model.conflicts.isEmpty {
            Button { model.showsConflicts = true } label: {
                Label("\(model.conflicts.count) \(model.conflicts.count == 1 ? "change needs" : "changes need") a review", systemImage: "arrow.triangle.branch")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .foregroundStyle(CupboardTheme.warning)
                    .cupboardCard()
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("planning-review-conflicts")
        }
        if let issue = model.errorMessage {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle")
                Text(issue).font(.footnote).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Retry") { Task { await model.synchronise() } }
                    .font(.footnote.bold())
            }
            .padding(14)
            .foregroundStyle(CupboardTheme.warning)
            .cupboardCard()
        }
    }
}

struct PlanningConflictView: View {
    @ObservedObject var model: PlanningViewModel
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Someone changed the same item. Your change is saved here until you choose.")
                        .font(.subheadline)
                    Text("Retrying your change replaces the latest shared fields. Use latest discards your local change.")
                        .font(.footnote).foregroundStyle(CupboardTheme.secondaryText)
                }
                ForEach(model.conflicts) { conflict in
                    Section {
                        if let reason = conflict.reason {
                            Label(reason, systemImage: "exclamationmark.triangle")
                                .font(.footnote).foregroundStyle(CupboardTheme.warning)
                            Text("Edit the item to correct it, then retry your change. Or use latest to discard it.")
                                .font(.footnote).foregroundStyle(CupboardTheme.secondaryText)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Your change").font(.caption.weight(.semibold)).foregroundStyle(CupboardTheme.secondaryText)
                            Text(model.localSummary(for: conflict)).font(.subheadline)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Latest shared version").font(.caption.weight(.semibold)).foregroundStyle(CupboardTheme.secondaryText)
                            Text(conflict.current?.deleted == true ? "Removed on another device" : conflict.current?.payload.reviewDetails ?? "No shared item")
                                .font(.subheadline)
                        }
                        Button("Use latest") { Task { await model.useLatest(conflict) } }
                        if conflict.current?.deleted != true || conflict.current?.kind != .leaveSettings {
                            Button(conflict.current?.deleted == true ? "Save mine as new" : "Retry my change") {
                                Task { await model.retry(conflict) }
                            }
                        }
                    }
                }
                if model.conflicts.isEmpty {
                    Text("All changes reviewed.").foregroundStyle(CupboardTheme.secondaryText)
                }
            }
            .scrollContentBackground(.hidden)
            .background(CupboardTheme.background)
            .navigationTitle("Review changes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .tint(CupboardTheme.forest)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

struct PlanningFormError: View {
    var message: String?
    var body: some View {
        if let message {
            Section {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(CupboardTheme.low)
                    .accessibilityLabel("Error: \(message)")
            }
        }
    }
}

struct PlanningSectionTitle: View {
    var title: String
    var body: some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(CupboardTheme.secondaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 6)
    }
}
