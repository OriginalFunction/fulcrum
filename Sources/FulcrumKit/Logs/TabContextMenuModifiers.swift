/// Framework-independent modifiers for the tab's Shift-F10 shortcut.
/// Shift is required; Command, Control and Option veto it. Function,
/// Caps Lock and Numeric Pad never affect the decision.
public struct TabContextMenuModifiers: OptionSet, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let shift = Self(rawValue: 1 << 0)
    public static let command = Self(rawValue: 1 << 1)
    public static let control = Self(rawValue: 1 << 2)
    public static let option = Self(rawValue: 1 << 3)
    public static let function = Self(rawValue: 1 << 4)
    public static let capsLock = Self(rawValue: 1 << 5)
    public static let numericPad = Self(rawValue: 1 << 6)

    public var opensContextMenu: Bool {
        contains(.shift) && isDisjoint(with: [.command, .control, .option])
    }
}
