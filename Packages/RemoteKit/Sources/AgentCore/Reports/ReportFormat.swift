import Foundation
import RemoteKit

/// How the agent writes numbers in its reports, in the language of the iPhone being answered.
public enum ReportFormat {
    /// Memory sizes (binary units, like Activity Monitor).
    public static func size(_ bytes: UInt64) -> String {
        Int64(bytes).formatted(.byteCount(style: .memory).locale(Localization.currentLocale))
    }

    /// File and disk sizes (decimal units, like Finder).
    public static func fileSize(_ bytes: UInt64) -> String {
        Int64(bytes).formatted(.byteCount(style: .file).locale(Localization.currentLocale))
    }

    /// Whole numbers in the language being answered in (thousands separator included).
    public static func number(_ value: Int) -> String {
        value.formatted(.number.locale(Localization.currentLocale))
    }

    /// Fixed decimals in the language being answered in («1,25» in Spanish, «1.25» in English).
    public static func decimal(_ value: Double, digits: Int) -> String {
        value.formatted(.number.precision(.fractionLength(digits)).grouping(.never).locale(Localization.currentLocale))
    }

    public static func percent(_ fraction: Double) -> String {
        // No space: that way the iPhone recognizes it as a percentage and adds a bar.
        "\(Int((fraction * 100).rounded()))%"
    }

    /// Only the main figure gets a bar: the others, with a space, stay as text.
    public static func spaced(_ value: String) -> String {
        value.replacingOccurrences(of: "%", with: " %")
    }

    public static func temperature(_ celsius: Double) -> String {
        "\(Int(celsius.rounded())) °C"
    }
}
