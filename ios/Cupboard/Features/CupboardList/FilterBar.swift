import SwiftUI

struct FilterBar: View {
    let options: [String]
    @Binding var selection: String

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(options, id: \.self) { option in
                    Button {
                        selection = option
                    } label: {
                        Text(option)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 15)
                            .frame(minHeight: 44)
                            .foregroundStyle(selection == option ? Color.white : CupboardTheme.text)
                            .background(
                                selection == option ? CupboardTheme.forestFill : CupboardTheme.surface,
                                in: Capsule()
                            )
                            .overlay {
                                Capsule().stroke(CupboardTheme.separator, lineWidth: selection == option ? 0 : 1)
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selection == option ? .isSelected : [])
                    .accessibilityIdentifier("filter-\(option)")
                }
            }
        }
        .contentMargins(.horizontal, 0)
    }
}
