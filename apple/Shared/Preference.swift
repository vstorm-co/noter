import SwiftUI

/// Names of settings that both apps have.
enum Preference {
    static let appearance = "appearance"
    static let textSize = "textSize"
    static let standardProperties = "standardProperties"

    static func colorScheme(_ appearance: String) -> ColorScheme? {
        appearance == "light" ? .light : appearance == "dark" ? .dark : nil
    }
}
