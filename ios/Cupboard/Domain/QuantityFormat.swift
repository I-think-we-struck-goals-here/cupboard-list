import Foundation

enum QuantityFormat {
    static let scale: Int64 = 1_000

    static func parse(_ text: String, allowNegative: Bool = false, locale: Locale = .current) -> Int64? {
        var normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return nil }

        let separator = locale.decimalSeparator ?? "."
        if separator != "." {
            normalized = normalized.replacingOccurrences(of: separator, with: ".")
        }
        normalized = normalized.replacingOccurrences(of: ",", with: ".")

        guard let decimal = Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX")) else {
            return nil
        }

        let scaled = NSDecimalNumber(decimal: decimal)
            .multiplying(by: NSDecimalNumber(value: scale))
            .rounding(accordingToBehavior: DecimalRounding())
            .int64Value

        guard allowNegative || scaled >= 0 else { return nil }
        return scaled
    }

    static func string(_ milliunits: Int64) -> String {
        let isNegative = milliunits < 0
        let absolute = Swift.abs(milliunits)
        let whole = absolute / scale
        let remainder = absolute % scale
        let sign = isNegative ? "-" : ""

        guard remainder != 0 else { return "\(sign)\(whole)" }
        let decimals = String(format: "%03lld", remainder)
            .replacingOccurrences(of: "0+$", with: "", options: .regularExpression)
        return "\(sign)\(whole).\(decimals)"
    }
}

private final class DecimalRounding: NSObject, NSDecimalNumberBehaviors, @unchecked Sendable {
    func roundingMode() -> Decimal.RoundingMode { .plain }
    func scale() -> Int16 { 0 }
    func exceptionDuringOperation(
        _ operation: Selector,
        error: NSDecimalNumber.CalculationError,
        leftOperand: NSDecimalNumber,
        rightOperand: NSDecimalNumber?
    ) -> NSDecimalNumber? {
        nil
    }
}

