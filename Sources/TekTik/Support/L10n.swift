import Foundation
import TekTikCore

/// İki dilli (Türkçe / İngilizce) hafif yerelleştirme. Metinler kullanıldıkları yerde durur:
/// `T("Ayarlar", "Settings")`.
enum L10n {
    enum Lang { case tr, en }

    /// Ana iş parçacığından ayarlanır (SettingsStore). Varsayılan: sistem dili.
    nonisolated(unsafe) static var preference: AppLanguage = .system

    static var current: Lang {
        switch preference {
        case .turkish: return .tr
        case .english: return .en
        case .system:
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? "tr"
            return preferred.hasPrefix("tr") ? .tr : .en
        }
    }

    static var locale: Locale {
        Locale(identifier: current == .tr ? "tr_TR" : "en_US")
    }
}

@inline(__always)
func T(_ tr: String, _ en: String) -> String {
    L10n.current == .tr ? tr : en
}
