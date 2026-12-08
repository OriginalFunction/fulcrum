/// Log typography in points, independent of the interface text preference.
/// Equal 2pt steps keep zoom predictable; Small preserves the shipped 10pt caption.
public enum LogTextSize: String, CaseIterable, Sendable {
    case small, medium, large, extraLarge

    public var title: String {
        switch self {
        case .small: "Small"
        case .medium: "Medium"
        case .large: "Large"
        case .extraLarge: "Extra Large"
        }
    }

    public var pointSize: Double {
        switch self {
        case .small: 10
        case .medium: 12
        case .large: 14
        case .extraLarge: 16
        }
    }

    public var scale: Double { pointSize / Self.small.pointSize }
    public var smaller: Self {
        switch self {
        case .small, .medium: .small
        case .large: .medium
        case .extraLarge: .large
        }
    }
    public var larger: Self {
        switch self {
        case .small: .medium
        case .medium: .large
        case .large, .extraLarge: .extraLarge
        }
    }
}
