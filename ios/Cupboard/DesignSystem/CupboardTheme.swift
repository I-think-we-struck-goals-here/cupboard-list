import SwiftUI

enum CupboardTheme {
    static let background = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.08, green: 0.09, blue: 0.08, alpha: 1)
                : UIColor(red: 0.97, green: 0.95, blue: 0.90, alpha: 1)
        }
    )
    static let surface = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.13, green: 0.14, blue: 0.13, alpha: 1)
                : UIColor(red: 1.0, green: 0.99, blue: 0.96, alpha: 1)
        }
    )
    static let text = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.95, green: 0.94, blue: 0.90, alpha: 1)
                : UIColor(red: 0.13, green: 0.14, blue: 0.13, alpha: 1)
        }
    )
    static let secondaryText = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.72, green: 0.72, blue: 0.68, alpha: 1)
                : UIColor(red: 0.33, green: 0.34, blue: 0.31, alpha: 1)
        }
    )
    static let forest = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.42, green: 0.78, blue: 0.58, alpha: 1)
                : UIColor(red: 0.12, green: 0.32, blue: 0.22, alpha: 1)
        }
    )
    static let forestFill = Color(red: 0.12, green: 0.32, blue: 0.22)
    static let forestLight = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.18, green: 0.25, blue: 0.21, alpha: 1)
                : UIColor(red: 0.86, green: 0.91, blue: 0.86, alpha: 1)
        }
    )
    static let low = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.94, green: 0.42, blue: 0.30, alpha: 1)
                : UIColor(red: 0.67, green: 0.24, blue: 0.16, alpha: 1)
        }
    )
    static let warning = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.95, green: 0.68, blue: 0.22, alpha: 1)
                : UIColor(red: 0.57, green: 0.37, blue: 0.00, alpha: 1)
        }
    )
    static let separator = Color.secondary.opacity(0.18)
}

struct CupboardCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(CupboardTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(CupboardTheme.separator, lineWidth: 1)
            }
    }
}

extension View {
    func cupboardCard() -> some View {
        modifier(CupboardCardModifier())
    }
}
