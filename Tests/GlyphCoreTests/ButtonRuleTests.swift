import Testing
@testable import GlyphCore

@Suite struct ButtonRuleTests {
    @Test func keysForTypingAndShortcutsStayFree() {
        // Left and right Control, Shift, Option and Command, then A, Return, Space, the arrows and keypad 1.
        for usage in Array(0xE0...0xE7) + [0x04, 0x28, 0x2C, 0x4F, 0x52, 0x59] {
            #expect(!ButtonRule.isFree(usagePage: 7, usage: usage), "\(usage)")
        }
        for usage in [0x3A, 0x45, 0x68, 0x6E, 0x73] { #expect(ButtonRule.isFree(usagePage: 7, usage: usage), "\(usage)") }
        // Buttons of mice and gamepads, media keys, and what makers invent.
        for page in [0x09, 0x0C, 0xFF00] { #expect(ButtonRule.isFree(usagePage: page, usage: 0xE3)) }
    }
}
