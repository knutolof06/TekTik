import Foundation

/// Basılı tutulduğunda TekTık'ın o tıklamaya karışmamasını sağlayan tuş.
public enum BypassModifier: String, Codable, CaseIterable, Sendable {
    case none, command, option, control, shift, function
}

/// Tıklanan pencere öne gelirken uygulamanın diğer pencerelerine ne olacağı.
public enum RaiseScope: String, Codable, CaseIterable, Sendable {
    /// Yalnızca tıklanan pencere öne gelir (önerilen).
    case clickedWindow
    /// Uygulamanın tüm pencereleri öne gelir.
    case allWindows
}

public enum AppListMode: String, Codable, CaseIterable, Sendable {
    /// Listedeki uygulamalar hariç her yerde çalış.
    case everywhereExcept
    /// Yalnızca listedeki uygulamalarda çalış.
    case onlyListed
}

public enum AppLanguage: String, Codable, CaseIterable, Sendable {
    case system, turkish, english
}

public enum RippleStyle: String, Codable, CaseIterable, Sendable {
    case off, ring, pulse
}

/// Pencerenin nasıl etkinleştirileceği.
public enum FocusMethod: String, Codable, CaseIterable, Sendable {
    /// WindowServer üzerinden tek pencereyi hedefleyen hızlı yol (+ Erişilebilirlik desteği).
    case fast
    /// Yalnızca belgelenmiş Erişilebilirlik çağrıları (daha yavaş, en uyumlu).
    case compatible
}

public struct AppRule: Codable, Hashable, Identifiable, Sendable {
    public var bundleID: String
    public var displayName: String
    public var id: String { bundleID }

    public init(bundleID: String, displayName: String) {
        self.bundleID = bundleID
        self.displayName = displayName
    }
}

/// Genel kısayol (Carbon tuş kodu + Carbon değiştirici maskesi).
public struct HotKey: Codable, Equatable, Sendable {
    public var keyCode: UInt32
    public var carbonModifiers: UInt32

    public init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
    }

    /// ⌃⌥⌘T  (kVK_ANSI_T = 0x11, cmdKey 0x100 | optionKey 0x800 | controlKey 0x1000)
    public static let `default` = HotKey(keyCode: 0x11, carbonModifiers: 0x100 | 0x800 | 0x1000)
}

public struct Settings: Codable, Equatable, Sendable {
    // Genel
    public var enabled: Bool = true
    public var showMenuBarIcon: Bool = true
    public var language: AppLanguage = .system
    public var hasCompletedOnboarding: Bool = false
    public var pausedUntil: Date? = nil
    /// Günde bir kez yeni sürüm var mı diye bakılsın mı? (Kurulum her zaman onay ister.)
    public var autoCheckUpdates: Bool = true

    // Davranış
    public var handleOtherApps: Bool = true
    public var handleSameAppWindows: Bool = true
    public var handleRightClick: Bool = false
    public var handleMiddleClick: Bool = false
    public var bypassModifier: BypassModifier = .command
    public var raiseScope: RaiseScope = .clickedWindow

    // Uygulamalar
    public var appListMode: AppListMode = .everywhereExcept
    public var appRules: [AppRule] = []

    // Görsel geri bildirim
    public var rippleStyle: RippleStyle = .ring

    // Kısayol
    public var hotKeyEnabled: Bool = true
    public var hotKey: HotKey = .default

    // Gelişmiş
    /// Hedef pencerenin "anahtar pencere" olduğunu doğrulamak için en fazla beklenecek süre.
    public var activationTimeoutMs: Int = 150
    /// Doğrulamadan sonra tıklamayı bırakmadan önce eklenecek küçük bekleme.
    public var settleDelayMs: Int = 0
    public var focusMethod: FocusMethod = .fast
    public var diagnosticsEnabled: Bool = true

    public static let activationTimeoutRange = 40...400
    public static let settleDelayRange = 0...60

    public init() {}

    // Eski/yeni sürümler arasında anahtar eksikse varsayılana düşen toleranslı çözücü.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Settings()
        func v<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
        }
        enabled = v(.enabled, d.enabled)
        showMenuBarIcon = v(.showMenuBarIcon, d.showMenuBarIcon)
        language = v(.language, d.language)
        hasCompletedOnboarding = v(.hasCompletedOnboarding, d.hasCompletedOnboarding)
        pausedUntil = (try? c.decodeIfPresent(Date.self, forKey: .pausedUntil)) ?? nil
        autoCheckUpdates = v(.autoCheckUpdates, d.autoCheckUpdates)
        handleOtherApps = v(.handleOtherApps, d.handleOtherApps)
        handleSameAppWindows = v(.handleSameAppWindows, d.handleSameAppWindows)
        handleRightClick = v(.handleRightClick, d.handleRightClick)
        handleMiddleClick = v(.handleMiddleClick, d.handleMiddleClick)
        bypassModifier = v(.bypassModifier, d.bypassModifier)
        raiseScope = v(.raiseScope, d.raiseScope)
        appListMode = v(.appListMode, d.appListMode)
        appRules = v(.appRules, d.appRules)
        rippleStyle = v(.rippleStyle, d.rippleStyle)
        hotKeyEnabled = v(.hotKeyEnabled, d.hotKeyEnabled)
        hotKey = v(.hotKey, d.hotKey)
        activationTimeoutMs = v(.activationTimeoutMs, d.activationTimeoutMs)
        settleDelayMs = v(.settleDelayMs, d.settleDelayMs)
        focusMethod = v(.focusMethod, d.focusMethod)
        diagnosticsEnabled = v(.diagnosticsEnabled, d.diagnosticsEnabled)
        normalize()
    }

    /// Değerleri güvenli aralıklara çeker, kural listesini tekilleştirir.
    public mutating func normalize() {
        activationTimeoutMs = min(max(activationTimeoutMs, Self.activationTimeoutRange.lowerBound),
                                  Self.activationTimeoutRange.upperBound)
        settleDelayMs = min(max(settleDelayMs, Self.settleDelayRange.lowerBound),
                            Self.settleDelayRange.upperBound)
        var seen = Set<String>()
        appRules = appRules.filter { rule in
            let key = rule.bundleID.lowercased()
            guard !key.isEmpty, !seen.contains(key) else { return false }
            seen.insert(key)
            return true
        }
    }

    public func isPaused(at now: Date) -> Bool {
        guard let until = pausedUntil else { return false }
        return until > now
    }

    /// Bu uygulama için TekTık devrede mi? (liste kipine göre)
    public func isAppAllowed(bundleID: String?) -> Bool {
        let listed: Bool
        if let bundleID, !bundleID.isEmpty {
            let key = bundleID.lowercased()
            listed = appRules.contains { $0.bundleID.lowercased() == key }
        } else {
            listed = false
        }
        switch appListMode {
        case .everywhereExcept: return !listed
        case .onlyListed: return listed
        }
    }
}
