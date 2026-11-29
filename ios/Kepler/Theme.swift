import SwiftUI
import UIKit

/// Canonical I Am Now Design Language v2.1 palette and surface tokens.
enum KeplerTheme {
    static let pageSurface = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(hex: 0x101B18)
            : UIColor(hex: 0xFBFAF7)
    })

    static let secondarySurface = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(hex: 0x182722)
            : UIColor(hex: 0xF1F4F0)
    })

    static let elevatedSurface = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(hex: 0x1F322C)
            : UIColor(hex: 0xFFFFFF)
    })

    static let mainInk = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(hex: 0xF5F7F3)
            : UIColor(hex: 0x182421)
    })

    static let secondaryInk = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(hex: 0xBAC7C0)
            : UIColor(hex: 0x52615C)
    })

    static let tealAction = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(hex: 0x00C4AA)
            : UIColor(hex: 0x007D70)
    })

    static let tealOnAction = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(hex: 0x101B18)
            : UIColor(hex: 0xFFFFFF)
    })

    static let goldEmphasis = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(hex: 0xD4A94E)
            : UIColor(hex: 0x8A6424)
    })

    static let borderSubtle = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 1.0, alpha: 0.10)
            : UIColor(white: 0.0, alpha: 0.08)
    })

    static let statusSuccess = Color(UIColor(hex: 0x34C759))
    static let statusWarning = Color(UIColor(hex: 0xFF9500))
    static let statusError = Color(UIColor(hex: 0xFF3B30))
}

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1.0) {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b, alpha: alpha)
    }
}
