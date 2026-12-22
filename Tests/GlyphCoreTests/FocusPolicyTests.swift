import Testing
@testable import GlyphCore

@Suite struct FocusPolicyTests {
    private func decide(_ f: FocusSnapshot?, _ app: String? = "com.example.app", window: Bool = true) -> Delivery {
        FocusPolicy.decide(focus: f, bundleID: app, hasFocusedWindow: window)
    }
    @Test func editableFieldsGetText() {
        #expect(decide(.init(role: "AXTextField", isValueSettable: true)) == .insert)
        #expect(decide(.init(role: "AXTextArea", isSelectedTextSettable: true)) == .insert)
    }
    @Test func passwordFieldsAreNeverPastedInto() {
        #expect(decide(.init(role: "AXTextField", subrole: "AXSecureTextField", isValueSettable: true)) == .copyOnly)
    }
    @Test func contentEditable() {
        #expect(decide(.init(role: "AXGroup", isSelectedTextSettable: true, hasSelectedTextRange: true)) == .insert)
    }
    @Test func controlsAndPagesOnlyCopy() {
        #expect(decide(.init(role: "AXButton")) == .copyOnly)
        #expect(decide(.init(role: "AXList"), "com.apple.finder") == .copyOnly)
        #expect(decide(nil, "com.apple.finder") == .copyOnly)
    }
    @Test func silentAppsKeepACopy() {
        #expect(decide(.init(role: "AXWebArea")) == .insertAndKeepCopy)
        #expect(decide(.init(role: "AXGroup")) == .insertAndKeepCopy)
        #expect(decide(nil) == .insertAndKeepCopy)
        #expect(decide(nil, window: false) == .copyOnly)
        #expect(decide(nil, nil) == .copyOnly)
    }
    @Test func terminalsAlwaysAcceptText() {
        #expect(decide(nil, "com.mitchellh.ghostty") == .insert)
        #expect(decide(.init(role: "AXTextArea"), "com.apple.Terminal") == .insert)
    }
}
