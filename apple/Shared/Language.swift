import Foundation

/// The language of the app. English unless the user picks another one, whatever the system uses.
nonisolated enum Language: String, CaseIterable, Identifiable {
    case en, pl

    static let key = "language"
    static var current: Self { UserDefaults.standard.string(forKey: key).flatMap(Self.init) ?? .en }

    var id: String { rawValue }
    var name: String { self == .en ? "English" : "Polski" }
    var locale: Locale { Locale(identifier: self == .en ? "en_GB" : "pl_PL") }

    /// Menus and dialogs of the system follow this setting from the next start.
    func apply() { UserDefaults.standard.set([rawValue], forKey: "AppleLanguages") }

    fileprivate static let polish = Bundle.main.url(forResource: "pl", withExtension: "lproj").flatMap(Bundle.init(url:)) ?? .main
}

/// Text for the user. The key is the English text; translations are in `Resources/pl.lproj`.
nonisolated func tr(_ text: String.LocalizationValue, in language: Language = .current) -> String {
    switch language {
    // No such table exists, so the key itself is used even when the system language is another one.
    case .en: String(localized: text, table: "Source", locale: language.locale)
    case .pl: String(localized: text, bundle: Language.polish, locale: language.locale)
    }
}
