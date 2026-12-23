/// Which buttons of an external device may start a dictation.
public enum ButtonRule {
    /// A key that types, or that is held for shortcuts, would start one all day long. That leaves the
    /// function keys, the keys next to them, Menu and F13 to F24.
    public static func isFree(usagePage: Int, usage: Int) -> Bool {
        guard usagePage == 0x07 else { return true }
        return (0x3A...0x49).contains(usage) || usage == 0x65 || (0x68...0x73).contains(usage)
    }
}
