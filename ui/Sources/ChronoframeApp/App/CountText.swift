import Foundation

/// A count as the app writes it: in full, with the locale's grouping separator, never
/// abbreviated (chronoframe-planning#132, #133).
enum CountText {
    static func string(_ value: Int, locale: Locale = .current) -> String {
        value.formatted(.number.locale(locale))
    }
}
