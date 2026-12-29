import SwiftUI
import Testing
@testable import Folio

struct WindowAccessibilityTests {
    @MainActor
    @Test func reduceMotionSuppressesExplicitAndImplicitPaneAnimations() {
        var transaction = Transaction(animation: .default)
        FolioTheme(SettingsProfile()).applyMotionPreference(to: &transaction)
        #expect(transaction.animation != nil)
        #expect(!transaction.disablesAnimations)

        FolioTheme(SettingsProfile(), reduceMotion: true).applyMotionPreference(to: &transaction)
        #expect(transaction.animation == nil)
        #expect(transaction.disablesAnimations)
    }
}
