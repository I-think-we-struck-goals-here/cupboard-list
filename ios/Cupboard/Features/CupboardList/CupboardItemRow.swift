import SwiftUI

struct CupboardItemRow: View {
    let row: ProjectedItem
    let decrease: () -> Void
    let increase: () -> Void
    let setQuantity: () -> Void
    let edit: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(row.item.name)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(CupboardTheme.text)
                    .lineLimit(2)

                HStack(spacing: 5) {
                    if row.item.isRunningLow {
                        Label("Running low", systemImage: "exclamationmark.circle.fill")
                            .foregroundStyle(CupboardTheme.low)
                    }
                    if row.hasConflict {
                        Label("Needs review", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(CupboardTheme.warning)
                    }
                }
                .font(.caption.weight(.medium))
                .labelStyle(.titleAndIcon)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 0) {
                Button(action: decrease) {
                    Image(systemName: "minus")
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Decrease \(row.item.name) quantity")

                Button(action: setQuantity) {
                    Text(QuantityFormat.string(row.item.quantityMilliunits))
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                        .lineLimit(1)
                        .dynamicTypeSize(...DynamicTypeSize.xLarge)
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(minWidth: 52, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("\(row.item.name) quantity")
                .accessibilityValue(QuantityFormat.string(row.item.quantityMilliunits))
                .accessibilityHint("Double-tap to enter an exact quantity")

                Button(action: increase) {
                    Image(systemName: "plus")
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Increase \(row.item.name) quantity")
            }
            .foregroundStyle(CupboardTheme.forest)
            .background(CupboardTheme.forestLight.opacity(0.65), in: Capsule())
            .accessibilityElement(children: .contain)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: increase()
                case .decrement: decrease()
                @unknown default: break
                }
            }

            Button(action: edit) {
                Image(systemName: "pencil")
                    .frame(width: 44, height: 44)
            }
            .foregroundStyle(CupboardTheme.secondaryText)
            .accessibilityLabel("Edit \(row.item.name)")
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .frame(minHeight: 68)
        .accessibilityIdentifier("item-row-\(row.item.id)")
    }
}
