import SwiftUI

struct ActivityView: View {
    @ObservedObject var model: CupboardViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if !model.recoverableItems.isEmpty {
                    Section("Recently Deleted") {
                        ForEach(model.recoverableItems) { item in
                            HStack(spacing: 12) {
                                Image(systemName: "trash.slash")
                                    .foregroundStyle(CupboardTheme.secondaryText)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name).font(.body.weight(.semibold))
                                    Text("Deleted \((item.deletedAt ?? .now).formatted(.relative(presentation: .named)))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Restore") {
                                    Task { await model.restoreDeletedItem(item) }
                                }
                                .buttonStyle(.bordered)
                                .accessibilityLabel("Restore \(item.name)")
                            }
                            .frame(minHeight: 52)
                        }
                    }
                }

                Section("Shared Activity") {
                    if model.activity.isEmpty {
                        ContentUnavailableView(
                            "No activity available",
                            systemImage: "clock",
                            description: Text("Pull down or tap refresh after the shared service is connected.")
                        )
                    } else {
                        ForEach(model.activity) { entry in
                            ActivityRow(entry: entry)
                        }
                    }
                }

                Section {
                    ShareLink(item: backupJSON) {
                        Label("Export JSON Backup", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .accessibilityIdentifier("export-backup-button")
                } footer: {
                    Text("The export contains the current visible cupboard items and can be saved or sent as a backup.")
                }
            }
            .navigationTitle("Activity & Recovery")
            .navigationBarTitleDisplayMode(.inline)
            .refreshable {
                await model.loadActivity()
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task { await model.loadActivity() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("Refresh activity")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private var backupJSON: String {
        let payload = BackupPayload(
            exportedAt: Date(),
            items: model.rows.map(\.item).sorted { $0.id < $1.id }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(payload) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}

private struct ActivityRow: View {
    let entry: ActivityEntry

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(entry.status == .conflict ? CupboardTheme.warning : CupboardTheme.forest)
                .frame(width: 28, height: 28)
                .background(CupboardTheme.forestLight.opacity(0.5), in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.body.weight(.semibold))
                Text(deviceLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(entry.acceptedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
    }

    private var deviceLabel: String {
        if let deviceName = entry.deviceName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !deviceName.isEmpty {
            return deviceName
        }
        return entry.deviceId.isEmpty ? "Another iPhone" : "iPhone \(entry.deviceId.prefix(8))"
    }

    private var title: String {
        let name = entry.itemName ?? "Item"
        return switch entry.kind {
        case .createItem: "Added \(name)"
        case .adjustQuantity: "Adjusted \(name)"
        case .setQuantity: "Set \(name) quantity"
        case .patchItem: "Edited \(name)"
        case .deleteItem: "Deleted \(name)"
        case .restoreItem: "Restored \(name)"
        }
    }

    private var icon: String {
        switch entry.kind {
        case .createItem: "plus"
        case .adjustQuantity, .setQuantity: "number"
        case .patchItem: "pencil"
        case .deleteItem: "trash"
        case .restoreItem: "arrow.uturn.backward"
        }
    }
}

private struct BackupPayload: Codable {
    var exportedAt: Date
    var items: [CupboardItem]
}
