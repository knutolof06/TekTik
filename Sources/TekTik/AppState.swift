import AppKit
import Combine
import TekTikCore

/// Uygulamanın tek doğruluk kaynağı: ayarlar, istatistikler, izin durumu ve motorun yaşam döngüsü.
@MainActor
final class AppState: ObservableObject {
    enum Status: Equatable {
        case active
        case paused(until: Date)
        case disabled
        /// Hiç izin yok.
        case needsPermission
        /// Yalnızca seçili uygulamalar için izin verilmiş (macOS 27.3+); tam izin gerekli.
        case limitedPermission
        /// İzin tam ama olay musluğu kurulamadı (çoğunlukla yeniden başlatma gerekir).
        case engineFailed
        /// Bu macOS sürümünde pencere doğrulaması için gereken sistem çağrısı yok.
        case unsupported
    }

    // MARK: Yayınlanan durum

    @Published var settings: Settings {
        didSet { settingsDidChange(from: oldValue) }
    }
    @Published private(set) var stats: Stats
    @Published private(set) var diagnostics: [DiagnosticEntry] = []
    @Published private(set) var trust: Permissions.Trust = .none
    @Published private(set) var engineRunning: Bool = false
    @Published private(set) var engineFailed: Bool = false
    @Published private(set) var hotKeyRegistered: Bool = false
    @Published private(set) var loginItemEnabled: Bool = false
    @Published var loginItemMessage: String?
    /// Duraklatma geri sayımı gibi zamana bağlı arayüzler için saniyelik tik.
    @Published private(set) var now = Date()
    /// Hızlı yol şu an kullanılabilir mi? (Simgeler var ve olay gönderme erişimi etkin.)
    @Published private(set) var fastPathReady: Bool = true
    /// Deneme alanı: motorun kendi penceremizde yaptığı son etkinleştirme (henüz tüketilmemiş).
    private var lastOwnActivation: OwnActivation?

    struct OwnActivation {
        let date: Date
        let latencyMs: Double
        /// Motor, pencerenin anahtar olduğunu süre içinde doğrulayabildi mi?
        let confirmed: Bool
        let eventNumber: Int64
    }

    var accessibilityGranted: Bool { trust == .full }

    // MARK: Paylaşılan (iş parçacığı güvenli) kutular

    let settingsBox: Atomic<Settings>
    let ignoredWindows = Atomic<Set<UInt32>>([])
    private let ownWindows = OwnWindows()
    /// Güncelleme denetimi ve kurulumu (kendi yayınları olan ayrı bir nesne).
    let updates: UpdateController

    // MARK: Bileşenler

    private let defaults: UserDefaults
    private let engine: ClickEngine
    private let hotKey = GlobalHotKey()
    private let ripple = RippleOverlay()
    private var ring = RingBuffer<DiagnosticEntry>(capacity: 250)
    private var nextDiagnosticID: UInt64 = 1
    private var housekeeping: Timer?
    private var statsDirty = false
    private var lastStatsSave = Date.distantPast
    private var promptedForPermission = false
    private var lastStartAttempt = Date.distantPast
    private var tickCount = 0
    private var hotKeySuspended = false

    private static let settingsKey = "settings.v1"
    private static let statsKey = "stats.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var loaded = Settings()
        if let data = defaults.data(forKey: Self.settingsKey),
           let decoded = try? JSONDecoder().decode(Settings.self, from: data) {
            loaded = decoded
        }
        loaded.normalize()
        if let until = loaded.pausedUntil, until <= Date() { loaded.pausedUntil = nil }
        settings = loaded

        if let data = defaults.data(forKey: Self.statsKey),
           let decoded = try? JSONDecoder().decode(Stats.self, from: data) {
            stats = decoded
        } else {
            stats = Stats()
        }

        settingsBox = Atomic(loaded)
        updates = UpdateController(defaults: defaults)
        engine = ClickEngine(settings: settingsBox, ignoredWindows: ignoredWindows, ownWindows: ownWindows)
        L10n.preference = loaded.language
    }

    // MARK: Yaşam döngüsü

    func start() {
        ripple.prepare()
        if let n = ripple.windowNumber { ignoredWindows.mutate { $0.insert(n) } }
        ownWindows.startObserving()

        engine.onEvent = { [weak self] event in
            DispatchQueue.main.async { self?.handle(event) }
        }
        hotKey.onPressed = { [weak self] in self?.toggleEnabled() }

        refreshLoginItem()
        applyHotKey()
        refreshPermissionAndEngine()

        updates.isAutomatic = { [weak self] in self?.settings.autoCheckUpdates ?? true }
        updates.willRelaunch = { [weak self] in self?.saveStats(force: true) }
        updates.start()

        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        housekeeping = timer
    }

    func shutdown() {
        housekeeping?.invalidate()
        housekeeping = nil
        updates.stop()
        engine.stop()
        hotKey.unregister()
        saveStats(force: true)
    }

    private func tick() {
        let current = Date()
        if let until = settings.pausedUntil {
            if until <= current {
                settings.pausedUntil = nil
            }
            now = current // yalnızca duraklatılmışken arayüzü saniyede bir yenile
        }
        refreshPermissionAndEngine()
        tickCount += 1
        if engineRunning, tickCount % 3 == 0 { engine.surveyOverlays() }
        if tickCount % 10 == 0 { refreshFastPath() }
        saveStats(force: false)
    }

    // MARK: Durum özeti

    var status: Status {
        switch trust {
        case .none: return .needsPermission
        case .limited: return .limitedPermission
        case .full: break
        }
        if !PrivateAPI.canVerifyKeyWindow { return .unsupported }
        if !settings.enabled { return .disabled }
        if let until = settings.pausedUntil, until > now { return .paused(until: until) }
        if engineFailed || !engineRunning { return .engineFailed }
        return .active
    }

    var statusTitle: String {
        switch status {
        case .active: return T("TekTık çalışıyor", "TekTık is running")
        case .paused(let until):
            let f = DateFormatter()
            f.locale = L10n.locale
            f.timeStyle = .short
            return T("Duraklatıldı — bitiş: \(f.string(from: until))", "Paused until \(f.string(from: until))")
        case .disabled: return T("TekTık kapalı", "TekTık is off")
        case .needsPermission: return T("\(Permissions.shortName) gerekli", "\(Permissions.shortName) required")
        case .limitedPermission: return T("İzin yalnızca seçili uygulamalar için", "Access is limited to chosen apps")
        case .engineFailed: return T("Tıklama dinleyicisi başlatılamadı", "Could not start the click listener")
        case .unsupported: return T("Bu macOS sürümü desteklenmiyor", "This macOS version is not supported")
        }
    }

    var statusDetail: String {
        switch status {
        case .active:
            return T("Pasif bir pencereye tıkladığında pencere öne gelir ve tıklaman aynı anda işler.",
                     "Clicking an inactive window brings it forward and the click acts right away.")
        case .paused:
            return T("Süre dolunca kendiliğinden yeniden açılır.", "It turns itself back on when the time is up.")
        case .disabled:
            return T("macOS’in standart davranışı geçerli: ilk tıklama yalnızca pencereyi etkinleştirir.",
                     "Standard macOS behaviour applies: the first click only activates the window.")
        case .needsPermission:
            return T("Tıklamaları görebilmek ve pencereleri etkinleştirebilmek için macOS bu izni şart koşuyor.",
                     "macOS requires this access so TekTık can see clicks and activate windows.")
        case .limitedPermission:
            return T("TekTık’ın her pencerede çalışabilmesi için “Sistem Korumalarını Geçersiz Kıl” seçeneği gerekiyor; “Uygulama Seç” yetmez.",
                     "TekTık needs “Override System Protections” to work in every window; “Choose Apps” is not enough.")
        case .engineFailed:
            return T("İzin verilmiş ama dinleyici kurulamadı. Çoğu zaman TekTık’ı yeniden başlatmak yeter; olmazsa Gelişmiş bölmesindeki sıfırlama adımını uygula.",
                     "Access is granted but the listener could not be installed. Restarting TekTık usually fixes it; otherwise follow the reset step in Advanced.")
        case .unsupported:
            return T("TekTık’ın “pencere etkin oldu mu?” doğrulaması için kullandığı sistem çağrısı bu sürümde yok. Tıklamalarına karışılmıyor; macOS’in standart davranışı geçerli.",
                     "The system call TekTık uses to verify that a window became active is missing in this version. Your clicks are left alone; standard macOS behaviour applies.")
        }
    }

    // MARK: Eylemler

    func toggleEnabled() {
        if settings.isPaused(at: Date()) {
            settings.pausedUntil = nil
            settings.enabled = true
        } else {
            settings.enabled.toggle()
        }
    }

    func pause(minutes: Int) {
        settings.enabled = true
        settings.pausedUntil = Date().addingTimeInterval(TimeInterval(minutes * 60))
        now = Date()
    }

    func resume() {
        settings.pausedUntil = nil
        settings.enabled = true
    }

    func isListed(bundleID: String) -> Bool {
        let key = bundleID.lowercased()
        return settings.appRules.contains { $0.bundleID.lowercased() == key }
    }

    func addRule(bundleID: String, displayName: String) {
        guard !bundleID.isEmpty, !isListed(bundleID: bundleID) else { return }
        settings.appRules.append(AppRule(bundleID: bundleID, displayName: displayName))
        settings.appRules.sort { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    func removeRule(bundleID: String) {
        let key = bundleID.lowercased()
        settings.appRules.removeAll { $0.bundleID.lowercased() == key }
    }

    func toggleRule(bundleID: String, displayName: String) {
        if isListed(bundleID: bundleID) {
            removeRule(bundleID: bundleID)
        } else {
            addRule(bundleID: bundleID, displayName: displayName)
        }
    }

    func setLoginItem(_ enabled: Bool) {
        switch LoginItem.setEnabled(enabled) {
        case .success:
            loginItemMessage = LoginItem.requiresApproval
                ? T("Sistem Ayarları › Genel › Oturum Açma Öğeleri’nden onay vermen gerekiyor.",
                    "Approve it in System Settings › General › Login Items.")
                : nil
        case .failure(let error):
            loginItemMessage = error.localizedDescription
        }
        refreshLoginItem()
    }

    func refreshLoginItem() {
        loginItemEnabled = LoginItem.isEnabled
    }

    func resetStats() {
        stats = Stats()
        saveStats(force: true)
    }

    func clearDiagnostics() {
        ring.removeAll()
        diagnostics = []
    }

    func resetSettings() {
        var fresh = Settings()
        fresh.hasCompletedOnboarding = settings.hasCompletedOnboarding
        fresh.autoCheckUpdates = settings.autoCheckUpdates
        settings = fresh
    }

    func previewRipple(at cgPoint: CGPoint, style: RippleStyle) {
        ripple.show(at: cgPoint, style: style)
    }

    /// Deneme alanı: alana ulaşan tıklama, motorun kendi penceremizi etkinleştirirken tuttuğu tıklamanın
    /// TA KENDİSİ mi? Olay numarası eşleşmeli (numara 16 bittir) ve kayıt taze olmalı. Eşleşirse kayıt
    /// tüketilir. Pencerenin başka bir yerine yapılan tıklamanın etkinleştirmesi alana mal edilmez.
    func consumeOwnActivation(eventNumber: Int, clickTime: Date) -> OwnActivation? {
        guard let activation = lastOwnActivation else { return nil }
        let age = clickTime.timeIntervalSince(activation.date)
        if age >= 2 { lastOwnActivation = nil }
        guard age >= -0.05, age < 2,
              Int64(eventNumber) & 0xFFFF == activation.eventNumber & 0xFFFF else { return nil }
        lastOwnActivation = nil
        return activation
    }

    /// Kısayol kaydedilirken genel kısayol askıya alınır; yoksa geçerli bileşim yakalanamaz ve
    /// basıldığında TekTık'ı açıp kapatır.
    func suspendHotKey() {
        guard !hotKeySuspended else { return }
        hotKeySuspended = true
        hotKey.unregister()
    }

    func resumeHotKey() {
        guard hotKeySuspended else { return }
        hotKeySuspended = false
        applyHotKey()
    }

    // MARK: İzin

    /// Sistem izin isteğini (bir kez) tetikler ve ilgili Sistem Ayarları bölmesini açar.
    func requestAccessibility() {
        if !promptedForPermission {
            promptedForPermission = true
            Permissions.prompt()
        }
        Permissions.openSettings()
    }

    func relaunch() {
        saveStats(force: true)
        Permissions.relaunch()
    }

    private func refreshFastPath() {
        let ready = PrivateAPI.canFocusByWindowID && !engine.isFastPathLatched
            && (trust != .full || PrivateAPI.canPostEvents())
        if ready != fastPathReady { fastPathReady = ready }
    }

    private func refreshPermissionAndEngine() {
        let current = Permissions.trust
        if current != trust {
            trust = current
            refreshFastPath()
        }

        if current == .full, PrivateAPI.canVerifyKeyWindow {
            if engine.isInstalled {
                engine.reenableIfNeeded()
                if engineFailed { engineFailed = false }
            } else if Date().timeIntervalSince(lastStartAttempt) >= 2 {
                lastStartAttempt = Date()
                let ok = engine.start()
                if engineFailed == ok { engineFailed = !ok }
            }
        } else {
            // Tam izin yokken (ya da geri alındıysa) musluk kurulu kalmamalı: sınırlı izinle çalışan bir
            // musluk fare olaylarını yavaşlatabilir.
            if engine.isInstalled { engine.stop() }
            if engineFailed { engineFailed = false }
        }
        let running = engine.isRunning
        if running != engineRunning { engineRunning = running }
    }

    // MARK: Motor olayları

    private func handle(_ event: EngineEvent) {
        switch event {
        case .activated(let info):
            stats.record(at: info.date, latencyMs: info.latencyMs, confirmed: info.confirmed)
            statsDirty = true
            if info.pid == getpid() {
                lastOwnActivation = OwnActivation(date: info.date, latencyMs: info.latencyMs,
                                                  confirmed: info.confirmed, eventNumber: info.eventNumber)
            }
            ripple.show(at: info.point, style: settings.rippleStyle)
            appendDiagnostic(date: info.date, appName: info.appName, windowID: info.windowID,
                             outcome: info.confirmed ? .activated(latencyMs: info.latencyMs, path: info.path)
                                                     : .timedOut(latencyMs: info.latencyMs, path: info.path))
        case .passed(let info):
            appendDiagnostic(date: info.date, appName: info.appName, windowID: info.windowID,
                             outcome: .passed(info.reason))
        }
    }

    private func appendDiagnostic(date: Date, appName: String, windowID: UInt32, outcome: DiagnosticEntry.Outcome) {
        guard settings.diagnosticsEnabled else { return }
        let entry = DiagnosticEntry(id: nextDiagnosticID, date: date, appName: appName,
                                    windowID: windowID, outcome: outcome)
        nextDiagnosticID += 1
        // Art arda gelen aynı "karışılmadı" satırlarını (ör. etkin pencerede peş peşe tıklamalar) tek satırda tut.
        if case .passed = outcome, let last = ring.elements.last,
           last.outcome == outcome, last.appName == appName, last.windowID == windowID {
            ring.replaceLast(entry)
        } else {
            ring.append(entry)
        }
        diagnostics = ring.elements
    }

    /// Görsel doğrulama anlık görüntüleri için örnek veri (yalnızca --render-snapshots kipinde çağrılır).
    func loadDemoData() {
        var demo = Stats()
        let today = Date()
        let counts = [3, 7, 12, 9, 15, 4, 0, 11, 18, 14, 9, 21, 16, 8]
        for (offset, count) in counts.reversed().enumerated() {
            guard let day = Calendar.current.date(byAdding: .day, value: -offset, to: today) else { continue }
            for index in 0..<count {
                demo.record(at: day, latencyMs: 14 + Double((index * 7) % 23), confirmed: index % 9 != 8)
            }
        }
        stats = demo
        let samples: [(String, DiagnosticEntry.Outcome)] = [
            ("Finder", .activated(latencyMs: 18, path: .fast)),
            ("Safari", .passed(.alreadyKey)),
            ("Visual Studio Code", .activated(latencyMs: 31, path: .fast)),
            ("Dock", .passed(.systemLayer)),
            ("Slack", .activated(latencyMs: 52, path: .assisted)),
            ("Notlar", .passed(.modifierBypass)),
            ("Xcode", .timedOut(latencyMs: 150, path: .assisted)),
        ]
        for (index, sample) in samples.enumerated() {
            ring.append(DiagnosticEntry(id: nextDiagnosticID, date: today.addingTimeInterval(Double(index - samples.count) * 7),
                                        appName: sample.0, windowID: UInt32(100 + index), outcome: sample.1))
            nextDiagnosticID += 1
        }
        diagnostics = ring.elements
    }

    // MARK: Kalıcılık

    private func settingsDidChange(from old: Settings) {
        guard settings != old else { return }
        settingsBox.value = settings
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: Self.settingsKey)
        }
        if settings.language != old.language {
            L10n.preference = settings.language
        }
        if settings.hotKey != old.hotKey || settings.hotKeyEnabled != old.hotKeyEnabled {
            applyHotKey()
        }
        if !settings.diagnosticsEnabled, old.diagnosticsEnabled {
            clearDiagnostics()
        }
        if settings.autoCheckUpdates, !old.autoCheckUpdates {
            updates.checkIfDue()
        }
    }

    private func applyHotKey() {
        guard !hotKeySuspended else { return }
        if settings.hotKeyEnabled {
            hotKeyRegistered = hotKey.register(settings.hotKey)
        } else {
            hotKey.unregister()
            hotKeyRegistered = false
        }
    }

    private func saveStats(force: Bool) {
        guard statsDirty || force else { return }
        guard force || Date().timeIntervalSince(lastStatsSave) > 10 else { return }
        if let data = try? JSONEncoder().encode(stats) {
            defaults.set(data, forKey: Self.statsKey)
        }
        statsDirty = false
        lastStatsSave = Date()
    }
}
