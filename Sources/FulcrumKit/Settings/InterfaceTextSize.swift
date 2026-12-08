/// Interface typography only. Standard preserves the macOS base sizes;
/// 20% steps offer a legible increase without shrinking existing text.
public enum InterfaceTextSize: String, CaseIterable, Sendable {
    case standard, large, extraLarge

    public var title: String {
        switch self {
        case .standard: "Standard"
        case .large: "Large"
        case .extraLarge: "Extra Large"
        }
    }

    public var scale: Double {
        switch self {
        case .standard: 1
        case .large: 1.2
        case .extraLarge: 1.4
        }
    }
}
