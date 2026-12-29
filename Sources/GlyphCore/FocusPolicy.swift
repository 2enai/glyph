import Foundation

/// What the Accessibility API says about the focused element.
public struct FocusSnapshot: Sendable, Equatable {
    public var role: String?
    public var subrole: String?
    public var isValueSettable: Bool
    public var isSelectedTextSettable: Bool
    public var hasSelectedTextRange: Bool
    public var isEnabled: Bool

    public init(
        role: String?, subrole: String? = nil, isValueSettable: Bool = false,
        isSelectedTextSettable: Bool = false, hasSelectedTextRange: Bool = false, isEnabled: Bool = true
    ) {
        self.role = role
        self.subrole = subrole
        self.isValueSettable = isValueSettable
        self.isSelectedTextSettable = isSelectedTextSettable
        self.hasSelectedTextRange = hasSelectedTextRange
        self.isEnabled = isEnabled
    }
}

public enum Delivery: Sendable, Equatable {
    /// Definitely a text field: paste, then put the old clipboard back.
    case insert
    /// The app does not say. Paste, and leave the text on the clipboard so it is never lost.
    case insertAndKeepCopy
    /// Not a text field: clipboard only.
    case copyOnly
}

public enum FocusPolicy {
    static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
    static let nonTextRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXMenu", "AXMenuItem",
        "AXMenuBar", "AXMenuBarItem", "AXSlider", "AXImage", "AXLink", "AXTable", "AXOutline", "AXList",
        "AXBrowser", "AXRow", "AXCell", "AXColumn", "AXToolbar", "AXTabGroup", "AXDisclosureTriangle",
        "AXIncrementor", "AXColorWell", "AXStaticText", "AXDockItem", "AXScrollBar", "AXSplitter",
    ]
    /// Terminals draw their own text view and often report it as a plain group or nothing.
    public static let alwaysTextApps: Set<String> = [
        "com.mitchellh.ghostty", "com.googlecode.iterm2", "com.apple.Terminal", "org.alacritty",
        "io.alacritty", "dev.warp.Warp-Stable", "co.zeit.hyper", "net.kovidgoyal.kitty",
        "com.github.wez.wezterm", "dev.zed.Zed",
    ]

    /// - Parameter focus: nil when the app reported no focused element.
    public static func decide(focus: FocusSnapshot?, bundleID: String?, hasFocusedWindow: Bool) -> Delivery {
        guard let bundleID else { return .copyOnly }

        if let focus, let role = focus.role {
            // Never paste into password fields.
            if focus.subrole == "AXSecureTextField" { return .copyOnly }
            if textRoles.contains(role) {
                // A read-only text view has a text role too, but nothing in it can be set.
                let writable = focus.isValueSettable || focus.isSelectedTextSettable
                if writable && focus.isEnabled { return .insert }
                return alwaysTextApps.contains(bundleID) ? .insert : (focus.isEnabled ? .insertAndKeepCopy : .copyOnly)
            }
            if alwaysTextApps.contains(bundleID) { return .insert }
            // contenteditable regions often surface as a group with a settable selection.
            if focus.isSelectedTextSettable && focus.hasSelectedTextRange { return .insert }
            // Browsers often report the page instead of the field inside it, so a web area
            // may or may not be a text box. Pasting into a plain page does nothing.
            if role == "AXWebArea" { return .insertAndKeepCopy }
            if nonTextRoles.contains(role) { return .copyOnly }
        }

        if alwaysTextApps.contains(bundleID) { return .insert }
        if bundleID == "com.apple.finder" || bundleID == "com.apple.dock" { return .copyOnly }
        // Many Electron and custom-drawn apps expose nothing. Pasting is harmless when
        // there is no text field, and the copy stays available.
        return hasFocusedWindow ? .insertAndKeepCopy : .copyOnly
    }
}
