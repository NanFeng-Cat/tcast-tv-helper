import UIKit

public enum PlatformClipboard {
    public static func copy(_ text: String) {
        UIPasteboard.general.string = text
    }
}
