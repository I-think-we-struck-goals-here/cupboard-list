import SwiftUI

struct SyncDetailsView: View {
    @ObservedObject var model: CupboardViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    SyncStatusView(state: model.syncState)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }

                Section("How saving works") {
                    DetailRow(
                        icon: "iphone.gen3",
                        title: "Saved here first",
                        detail: "Every tap is stored on this iPhone before syncing starts."
                    )
                    DetailRow(
                        icon: "arrow.triangle.2.circlepath",
                        title: "Safe retries",
                        detail: "A stable command ID means a lost response cannot apply the same change twice."
                    )
                    DetailRow(
                        icon: "person.2",
                        title: "No silent conflicts",
                        detail: "If both iPhones edit the same value, the app asks which version to keep."
                    )
                }

                Section {
                    Button {
                        Task { await model.synchronise() }
                    } label: {
                        Label("Sync Now", systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                }
            }
            .navigationTitle("Sync Status")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private struct DetailRow: View {
    let icon: String
    let title: String
    let detail: String

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.semibold))
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: icon)
                .foregroundStyle(CupboardTheme.forest)
        }
        .padding(.vertical, 4)
    }
}

