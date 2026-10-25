import SwiftUI

struct SyncStatusView: View {
    let state: SyncPresentationState

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .symbolEffect(.rotate, isActive: isSyncing)
                .foregroundStyle(colour)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(CupboardTheme.text)
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(CupboardTheme.secondaryText)
                    .lineLimit(2)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption.bold())
                .foregroundStyle(CupboardTheme.secondaryText)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        .cupboardCard()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title). \(detail)")
    }

    private var title: String {
        switch state {
        case .loading: "Opening cupboard"
        case .synced: "All changes saved"
        case .syncing: "Saving changes"
        case .offline: "Offline"
        case .failed: "Couldn’t sync"
        case .needsAttention: "Update needs your choice"
        }
    }

    private var detail: String {
        switch state {
        case .loading:
            "Loading the safe copy on this iPhone"
        case let .synced(lastSync):
            lastSync.map { "Last checked \($0.formatted(date: .omitted, time: .shortened))" }
                ?? "Shared between both iPhones"
        case let .syncing(count):
            count == 1 ? "1 change is safe on this iPhone" : "\(count) changes are safe on this iPhone"
        case let .offline(count):
            count == 0 ? "Showing the saved copy on this iPhone" : "\(count) changes will retry automatically"
        case let .failed(message, count):
            count == 0 ? message : "\(count) changes are safe here and will retry"
        case let .needsAttention(conflicts, pending):
            "\(conflicts) to review, \(pending) still waiting to sync"
        }
    }

    private var icon: String {
        switch state {
        case .loading: "shippingbox"
        case .synced: "checkmark.circle.fill"
        case .syncing: "arrow.triangle.2.circlepath"
        case .offline: "wifi.slash"
        case .failed: "exclamationmark.circle.fill"
        case .needsAttention: "exclamationmark.triangle.fill"
        }
    }

    private var colour: Color {
        switch state {
        case .synced: CupboardTheme.forest
        case .needsAttention: CupboardTheme.warning
        case .failed: CupboardTheme.low
        default: CupboardTheme.secondaryText
        }
    }

    private var isSyncing: Bool {
        if case .syncing = state { true } else { false }
    }
}
