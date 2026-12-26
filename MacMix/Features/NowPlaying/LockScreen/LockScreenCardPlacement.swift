import AppKit

enum LockScreenCardPlacement {
    static func bottomInset(screen: CGSize, playerHeight: CGFloat) -> CGFloat {
        let message = CFPreferencesCopyAppValue(
            "LoginwindowText" as CFString, "com.apple.loginwindow" as CFString
        ) as? String
        return bottomInset(screen: screen, playerHeight: playerHeight, message: message)
    }

    static func bottomInset(screen: CGSize, playerHeight: CGFloat, message: String?) -> CGFloat {
        // loginwindow exposes a full-screen window, not individual control frames.
        // Avatar tops were 187 pt at 822 pt (15) and 202 pt at 970 pt (27).
        let avatarTop = max(180, screen.height * 0.10 + 108)
        var contentTop = avatarTop
        if let message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // The first line sits about 55 pt above the avatar. Allow for wrapped
            // and explicit lines using a conservative estimate of the label width.
            let bounds = (message as NSString).boundingRect(
                with: CGSize(width: max(1, min(400, screen.width - 80)), height: screen.height),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)]
            )
            contentTop += 42 + ceil(bounds.height)
        }
        // Leave the upper quarter for the clock even for unusually long messages.
        let limit = screen.height * 0.75 - playerHeight
        return max(0, min(ceil(contentTop + 24), floor(limit)))
    }
}
