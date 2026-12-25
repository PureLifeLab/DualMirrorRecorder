import SwiftUI

extension ToolbarItemPlacement {
    /// Semantic leading toolbar placement that mirrors in RTL layouts on every
    /// supported OS. `.topBarLeading` only exists on iOS 17+, so fall back to
    /// `.navigationBarLeading` (also leading-relative) on iOS 16.
    static var semanticLeading: ToolbarItemPlacement {
        if #available(iOS 17.0, *) {
            return .topBarLeading
        }
        return .navigationBarLeading
    }

    /// Semantic trailing toolbar placement that mirrors in RTL layouts on every
    /// supported OS. `.topBarTrailing` only exists on iOS 17+.
    static var semanticTrailing: ToolbarItemPlacement {
        if #available(iOS 17.0, *) {
            return .topBarTrailing
        }
        return .navigationBarTrailing
    }
}
