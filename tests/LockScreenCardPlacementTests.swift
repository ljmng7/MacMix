import AppKit

@main
struct LockScreenCardPlacementTests {
    static func main() {
        for (screen, avatarTop, messageTop) in [
            (CGSize(width: 1408, height: 970), 202, 256),
            (CGSize(width: 1315, height: 822), 187, 242),
        ] {
            func inset(_ message: String?) -> CGFloat {
                LockScreenCardPlacement.bottomInset(screen: screen, playerHeight: 157, message: message)
            }
            let single = inset("Short message")
            precondition(inset(nil) >= CGFloat(avatarTop + 24))
            precondition(inset("  \n") == inset(nil))
            precondition(single >= CGFloat(messageTop + 24))
            precondition(single > inset(nil))
            precondition(inset("One\nTwo") > single)
            precondition(inset(String(repeating: "长消息", count: 30)) > single)
            precondition(inset(String(repeating: "Line\n", count: 100)) + 157 <= screen.height * 0.75)
        }
        print("Lock screen placement tests passed")
    }
}
