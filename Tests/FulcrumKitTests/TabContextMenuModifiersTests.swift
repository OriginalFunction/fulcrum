import Testing
@testable import FulcrumKit

@Test func shiftF10AcceptsIncidentalModifiersButRejectsOtherShortcutModifiers() {
    // Independent truth table: these are the only eight allowed combinations
    // among all 128 subsets of the seven modifier flags.
    let accepted: [TabContextMenuModifiers] = [
        [.shift],
        [.shift, .function],
        [.shift, .capsLock],
        [.shift, .numericPad],
        [.shift, .function, .capsLock],
        [.shift, .function, .numericPad],
        [.shift, .capsLock, .numericPad],
        [.shift, .function, .capsLock, .numericPad]
    ]
    for rawValue in UInt8(0)...UInt8(127) {
        let modifiers = TabContextMenuModifiers(rawValue: rawValue)
        #expect(modifiers.opensContextMenu == accepted.contains(modifiers),
                "Modifier mask: \(rawValue)")
    }
}
