import AppKit
import ApplicationServices
import TekTikCore

struct ActivationInfo {
    let date: Date
    let point: CGPoint
    let pid: pid_t
    let appName: String
    let windowID: UInt32
    let latencyMs: Double
    let confirmed: Bool
    let path: FocusPath
    /// Basış olayının numarası (16 bit); Deneme Alanı aynı tıklamayı tanımak için kullanır.
    let eventNumber: Int64
}

struct PassInfo {
    let date: Date
    let reason: PassReason
    let appName: String
    let windowID: UInt32
}

enum EngineEvent {
    case activated(ActivationInfo)
    case passed(PassInfo)
}

/// TekTık'ın kalbi.
///
/// Oturum düzeyinde etkin bir olay musluğu (CGEventTap) fare tuşu basışlarını uygulamalara ulaşmadan
/// önce görür. Basış, anahtar olmayan bir pencereye denk geliyorsa:
///   1. pencere etkinleştirilir (bkz. `WindowFocuser`),
///   2. hedef uygulama "etkinim, anahtar pencerem bu" diyene kadar basış birkaç milisaniye tutulur,
///   3. AYNI (özgün) basış olayı değiştirilmeden bırakılır.
/// Pencere artık anahtar olduğu için AppKit basışı "ilk tıklama" saymaz ve düğme/alan hemen tepki verir.
/// Olay yeniden üretilmediği için çift tetikleme olmaz; çift tıklama sayıları ve sürüklemeler bozulmaz.
///
/// Musluk kendi iş parçacığında çalışır; ana iş parçacığı (arayüz) hiçbir zaman bekletilmez.
/// Tek bir basış en fazla `hardCap` (+ bir Erişilebilirlik mesajı) kadar tutulur.
final class ClickEngine: @unchecked Sendable {
    /// Musluk iş parçacığından çağrılır. `start()`tan önce atanmalıdır.
    var onEvent: ((EngineEvent) -> Void)?

    private let settings: Atomic<Settings>
    private let ignoredWindows: Atomic<Set<UInt32>>
    private let ownWindows: OwnWindows
    private let ownPID = getpid()

    // Yaşam döngüsü (kilit altında)
    private let lock = NSLock()
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var runLoop: CFRunLoop?

    // Yalnızca musluk iş parçacığında kullanılan durum
    private let focuser = WindowFocuser()
    private var appCache: [pid_t: CachedApp] = [:]
    private var futile = BackoffTable<UInt32>()
    private var unresponsiveUntil: [pid_t: TimeInterval] = [:]
    private var lastKey: KnownKey?
    private var windowCache: [UInt32: (pid: pid_t, element: AXUIElement)] = [:]
    private var pending: PendingClick?
    private var lastCandidate: (pid: pid_t, duration: TimeInterval)?

    // Ana iş parçacığının güncellediği, musluğun okuduğu durum
    private let persistentOverlays = Atomic<Set<UInt32>>([])
    private var overlayAging = OverlayAging()

    private let postQueue = DispatchQueue(label: "TekTik.PostClick", qos: .userInitiated)

    /// Bir Erişilebilirlik mesajının yanıtı için en uzun bekleme (takılmış uygulamalar tıklamayı kilitlemesin).
    private static let axTimeout: Float = 0.12
    /// Bir basışın tutulabileceği mutlak üst sınır. Sistem, ~1 sn yanıt vermeyen musluğu devre dışı bırakır.
    private static let hardCap: TimeInterval = 0.55
    /// İlk Erişilebilirlik yanıtı bundan uzun süren uygulama "yavaş" sayılır.
    private static let slowRoundTrip: TimeInterval = 0.040
    /// Çok tıklamanın (çift/üçlü) sonraki basışları için sorguyu yinelememe süresi.
    private static let multiClickTTL: TimeInterval = 0.6
    /// "Bu öğe şu pencere" eşlemesinin geçerlilik süresi.
    private static let knownKeyTTL: TimeInterval = 10
    private static let unresponsiveBackoff: TimeInterval = 3
    /// Bırakıştan sonra pencere sırasına bakmadan önce beklenen süre (tıklamanın açtığı pencereler görünsün).
    private static let postClickDelay: TimeInterval = 0.13

    private struct CachedApp {
        let bundleID: String?
        let name: String
        let activatable: Bool
        let stamp: TimeInterval
    }

    /// En son anahtar olduğu doğrulanan pencere ve Erişilebilirlik öğesi.
    private struct KnownKey {
        let pid: pid_t
        let windowID: UInt32
        let element: AXUIElement
        let at: TimeInterval
    }

    /// Etkinleştirdiğimiz ve tuşu hâlâ basılı olan tıklama.
    private struct PendingClick {
        var track: ClickTrack
        let pid: pid_t
        let windowID: UInt32
        let kind: CandidateKind
        let isOwn: Bool
        let app: AXUIElement?
        let window: AXUIElement?
        let scope: RaiseScope
        let previousFrontPID: pid_t?
        /// Basış anında ekranda olan pencereler.
        let existingAtDown: Set<UInt32>
        /// Basış anında hedefin önünde olan normal düzeydeki pencereler.
        let aboveAtDown: Set<UInt32>
        let ignored: Set<UInt32>
        let result: FocusResult
    }

    init(settings: Atomic<Settings>, ignoredWindows: Atomic<Set<UInt32>>, ownWindows: OwnWindows) {
        self.settings = settings
        self.ignoredWindows = ignoredWindows
        self.ownWindows = ownWindows
    }

    // MARK: Yaşam döngüsü

    var isInstalled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return tap != nil
    }

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let tap else { return false }
        return CGEvent.tapIsEnabled(tap: tap)
    }

    /// Musluğu kurar. İzin yoksa (ya da sistem musluğu reddederse) `false` döner.
    @discardableResult
    func start() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if tap != nil { return true }

        // Bu süreçten giden tüm Erişilebilirlik mesajları için varsayılan zaman aşımı.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), Self.axTimeout)

        // Basışların yanında bırakma ve sürükleme olayları da maskede: tutulan bir basışın önüne geçemesinler
        // ve "tıklama mıydı, sürükleme mi?" sorusu yoklama yapmadan yanıtlanabilsin.
        // Fare HAREKETİ bilerek maskede değil; böylece basış tutulurken imleç asla takılmaz.
        let types: [CGEventType] = [
            .leftMouseDown, .leftMouseUp, .leftMouseDragged,
            .rightMouseDown, .rightMouseUp, .rightMouseDragged,
            .otherMouseDown, .otherMouseUp, .otherMouseDragged,
        ]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }

        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap,
                                           place: .headInsertEventTap,
                                           options: .defaultTap,
                                           eventsOfInterest: mask,
                                           callback: clickEngineTapCallback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            return false
        }
        guard let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            CFMachPortInvalidate(port)
            return false
        }

        let ready = DispatchSemaphore(value: 0)
        let box = RunLoopBox()
        let thread = Thread {
            let current = CFRunLoopGetCurrent()
            CFRunLoopAddSource(current, runLoopSource, .commonModes)
            box.runLoop = current
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "TekTik.EventTap"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()

        tap = port
        source = runLoopSource
        runLoop = box.runLoop
        CGEvent.tapEnable(tap: port, enable: true)
        return true
    }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        guard let port = tap else { return }
        CGEvent.tapEnable(tap: port, enable: false)
        if let runLoop {
            if let source { CFRunLoopRemoveSource(runLoop, source, .commonModes) }
            CFRunLoopStop(runLoop)
        }
        CFMachPortInvalidate(port)
        tap = nil
        source = nil
        runLoop = nil
    }

    /// Hızlı yol genel olarak askıya alındı mı? (Ayarlar bunu kullanıcıya bildirir.)
    var isFastPathLatched: Bool { focuser.isFastPathLatched }

    /// Sistem musluğu devre dışı bıraktıysa (zaman aşımı vb.) yeniden açar.
    func reenableIfNeeded() {
        lock.lock()
        defer { lock.unlock() }
        guard let tap, !CGEvent.tapIsEnabled(tap: tap) else { return }
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    /// Ana iş parçacığından, birkaç saniyede bir çağrılır: menü düzeyinde SÜREKLİ duran pencereleri
    /// (üçüncü taraf katmanları) öğrenir ki "menü açık" denetimi onları menü sanmasın.
    func surveyOverlays() {
        let ignored = ignoredWindows.value
        let visible = Set(WindowHitTest.onScreenWindows()
            .filter { $0.layer == WindowStack.popUpMenuLayer && $0.isVisible && !ignored.contains($0.id) }
            .map(\.id))
        let persistent = overlayAging.observe(visible)
        if persistent != persistentOverlays.value { persistentOverlays.value = persistent }
    }

    // MARK: Olay işleme (musluk iş parçacığı)

    fileprivate func handle(type: CGEventType, event: CGEvent) {
        switch type {
        case .leftMouseDown: process(button: .left, event: event)
        case .rightMouseDown: process(button: .right, event: event)
        case .otherMouseDown: process(button: .other, event: event)
        case .leftMouseDragged: dragged(button: .left, event: event)
        case .rightMouseDragged: dragged(button: .right, event: event)
        case .otherMouseDragged: dragged(button: .other, event: event)
        case .leftMouseUp: released(button: .left)
        case .rightMouseUp: released(button: .right)
        case .otherMouseUp: released(button: .other)
        case .tapDisabledByTimeout:
            // Bir basışı fazla uzun tuttuk: sorumlu uygulamayı bir süre rahat bırak.
            if let last = lastCandidate, last.duration > 0.4 {
                unresponsiveUntil[last.pid] = WindowFocuser.now() + 10
            }
            // Musluk kapalıyken bırakışı kaçırmış olabiliriz: bekleyen tıklama kaydı artık güvenilmez.
            pending = nil
            reenableIfNeeded()
        case .tapDisabledByUserInput:
            pending = nil
            reenableIfNeeded()
        default:
            break
        }
    }

    private func dragged(button: MouseButton, event: CGEvent) {
        guard pending?.track.button == button else { return }
        pending?.track.moved(to: event.location)
    }

    private func released(button: MouseButton) {
        guard let click = pending, click.track.button == button else { return }
        pending = nil
        postQueue.asyncAfter(deadline: .now() + Self.postClickDelay) { [weak self] in
            self?.postClickCheck(click)
        }
    }

    private func process(button: MouseButton, event: CGEvent) {
        // Aynı tuşun yeni basışı: bırakışını göremediğimiz eski kayıt artık geçersiz.
        if pending?.track.button == button { pending = nil }

        let s = settings.value
        guard s.enabled else { return }
        let date = Date()
        if s.isPaused(at: date) { return }

        let started = WindowFocuser.now()
        let point = event.location
        let ignored = ignoredWindows.value
        let frontPID = PrivateAPI.frontmostPID()
        let frontApp = frontPID.map { appInfo(for: $0) }
        let hit = WindowHitTest.window(at: point, ignoring: ignored)
        let targetApp = hit.map { appInfo(for: $0.pid) }

        let input = ClickInput(settings: s,
                               now: date,
                               button: button,
                               modifiers: Self.modifiers(from: event.flags),
                               hit: hit,
                               frontmostPID: frontPID,
                               frontmostBundleID: frontApp?.bundleID,
                               targetBundleID: targetApp?.bundleID,
                               targetIsActivatable: targetApp?.activatable ?? false)

        let appName = targetApp?.name ?? ""
        func pass(_ reason: PassReason) {
            guard s.diagnosticsEnabled else { return }
            onEvent?(.passed(PassInfo(date: date, reason: reason, appName: appName, windowID: hit?.id ?? 0)))
        }

        let window: WindowSnapshot
        let kind: CandidateKind
        switch DecisionEngine.evaluate(input) {
        case .pass(let reason):
            return pass(reason)
        case .candidate(let candidate, let candidateKind):
            window = candidate
            kind = candidateKind
        }

        let context = ClickContext(settings: s, date: date, started: started, point: point, button: button,
                                   clickState: event.getIntegerValueField(.mouseEventClickState),
                                   window: window, kind: kind, frontPID: frontPID, ignored: ignored,
                                   hardDeadline: started + min(Self.hardCap, Double(s.activationTimeoutMs) / 1000 + 0.15))

        let outcome = window.pid == ownPID ? activateOwn(context) : activateForeign(context)
        lastCandidate = (window.pid, WindowFocuser.now() - started)

        switch outcome {
        case .passed(let reason):
            pass(reason)
        case .focused(let click):
            pending = click
            onEvent?(.activated(ActivationInfo(date: date, point: point, pid: window.pid, appName: appName,
                                               windowID: window.id, latencyMs: click.result.latencyMs,
                                               confirmed: click.result.confirmed, path: click.result.path,
                                               eventNumber: event.getIntegerValueField(.mouseEventNumber))))
        }
    }

    private struct ClickContext {
        let settings: Settings
        let date: Date
        let started: TimeInterval
        let point: CGPoint
        let button: MouseButton
        let clickState: Int64
        let window: WindowSnapshot
        let kind: CandidateKind
        let frontPID: pid_t?
        let ignored: Set<UInt32>
        let hardDeadline: TimeInterval
    }

    private enum Handling {
        case passed(PassReason)
        case focused(PendingClick)
    }

    // MARK: Başka bir sürecin penceresi

    private func activateForeign(_ c: ClickContext) -> Handling {
        let window = c.window
        let pid = window.pid
        guard PrivateAPI.canVerifyKeyWindow else { return .passed(.unsupportedSystem) }

        // Çift/üçlü tıklamanın devamı: az önce anahtar olduğunu doğruladığımız pencere; yeniden sorma.
        if c.kind == .sameApp, c.clickState >= 2, let known = lastKey,
           known.pid == pid, known.windowID == window.id, c.started - known.at < Self.multiClickTTL {
            return .passed(.alreadyKey)
        }
        if let until = unresponsiveUntil[pid], until > c.started {
            return .passed(.accessibilityUnavailable)
        }

        let app = AX.application(pid, timeout: Self.axTimeout)
        var worstRoundTrip: TimeInterval = 0
        func unresponsive() -> Handling {
            unresponsiveUntil[pid] = WindowFocuser.now() + Self.unresponsiveBackoff
            if unresponsiveUntil.count > 64 {
                let now = WindowFocuser.now()
                unresponsiveUntil = unresponsiveUntil.filter { $0.value > now }
            }
            return .passed(.accessibilityUnavailable)
        }

        // En sık durum: tıklanan pencere zaten anahtar. Tek bir sorguyla anla ve çekil.
        if c.kind == .sameApp {
            let asked = WindowFocuser.now()
            let focused = AX.focusedWindow(of: app)
            worstRoundTrip = WindowFocuser.now() - asked
            switch focused {
            case .value(let element):
                var focusedID: UInt32?
                if let known = lastKey, known.pid == pid, c.started - known.at < Self.knownKeyTTL,
                   CFEqual(known.element, element) {
                    focusedID = known.windowID
                } else {
                    switch AX.windowID(of: element) {
                    case .value(let wid): focusedID = wid
                    case .failed(let error) where AX.isUnreachable(error): return unresponsive()
                    default: break
                    }
                }
                if let focusedID {
                    lastKey = KnownKey(pid: pid, windowID: focusedID, element: element, at: c.started)
                    if focusedID == window.id {
                        futile.clear(window.id)
                        return .passed(.alreadyKey)
                    }
                    // Yavaş yanıt veren uygulamada buradan ötesi (birkaç mesaj daha) basışı boşuna tutardı:
                    // etkin uygulamanın penceresi için tek yol çok mesajlı uyumlu yoldur.
                    guard WindowFocuser.now() < c.hardDeadline, worstRoundTrip <= Self.slowRoundTrip else {
                        return .passed(.appBusy)
                    }
                    // Anahtar pencere, tıklanan pencereye bağlı bir sayfa (sheet) ise pencerenin kendisi
                    // anahtar olamaz; beklemek boşuna olurdu.
                    if let parent = AX.element(element, kAXParentAttribute), !CFEqual(parent, app),
                       case .value(let parentID) = AX.windowID(of: parent), parentID == window.id {
                        futile.clear(window.id)
                        return .passed(.modalDialog)
                    }
                }
            case .failed(let error) where AX.isUnreachable(error):
                return unresponsive()
            default:
                break
            }
        }

        if futile.isBlocked(window.id, now: c.started) { return .passed(.unfocusable) }

        // Buradan sonrası yalnızca araya gireceğimiz tıklamalarda çalışır: ekrana bir kez bak.
        let windows = WindowHitTest.onScreenWindows()
        if WindowStack.openMenu(in: windows, ignoring: c.ignored, persistent: persistentOverlays.value) != nil {
            return .passed(.menuOpen)
        }

        // Hedefin, uygulamanın gerçek pencerelerinden biri olduğunu doğrula.
        var axWindow: AXUIElement?
        let resolved = resolveWindow(app: app, pid: pid, windowID: window.id, deadline: c.hardDeadline)
        worstRoundTrip = max(worstRoundTrip, resolved.firstRoundTrip)
        switch resolved.lookup {
        case .value(let element):
            axWindow = element
        case .none:
            // Etkin uygulamanın açılır penceresi, sayfası, otomatik tamamlama listesi…: dokunma.
            // (Pasif bir uygulamada ise bu bir sayfa/iletişim kutusu olabilir; etkinleştirmeyi dene.)
            if c.kind == .sameApp { return .passed(.notStandardWindow) }
        case .failed(let error):
            return AX.isUnreachable(error) ? unresponsive() : .passed(.accessibilityUnavailable)
        case .outOfTime:
            return .passed(.appBusy)
        }

        // Uygulama kilitleyici bir iletişim kutusu gösteriyorsa arkasındaki pencere anahtar olamaz.
        if let modal = WindowStack.modalPanel(of: pid, in: windows, excluding: window.id),
           WindowFocuser.now() < c.hardDeadline,
           case .value(let modalElement) = resolveWindow(app: app, pid: pid, windowID: modal.id,
                                                         deadline: c.hardDeadline).lookup,
           WindowFocuser.now() < c.hardDeadline,
           AX.bool(modalElement, kAXModalAttribute) == true {
            return .passed(.modalDialog)
        }

        // Arka plandaki pencerenin kapat / küçült düğmesi: macOS bunları uygulamayı etkinleştirmeden
        // çalıştırır; "ilk tıklama" sorunu yoktur. Araya girmek yalnızca gereksiz bir odak değişimi olurdu.
        if let axWindow, let bounds = windows.first(where: { $0.id == window.id })?.bounds,
           WindowControls.isInTitleStrip(c.point, windowBounds: bounds),
           isWindowControl(axWindow, at: c.point, deadline: c.hardDeadline) {
            return .passed(.windowControl)
        }

        let target = FocusTarget(pid: pid, windowID: window.id, kind: c.kind,
                                 backend: .accessibility(app: app, window: axWindow))
        let now = WindowFocuser.now()
        guard now < c.hardDeadline else { return .passed(.appBusy) }
        let slow = worstRoundTrip > Self.slowRoundTrip
        let focusRequest = request(c, slowApp: slow)
        // Yavaş yanıt veren uygulamada çok mesajlı uyumlu yol basışı gereğinden uzun tutardı: karışma.
        if slow, !focuser.willUseFastPath(for: target, request: focusRequest, now: now) {
            return .passed(.appBusy)
        }

        let result = focuser.focus(target, focusRequest)
        let finished = WindowFocuser.now()
        switch result.outcome {
        case .confirmed:
            if let axWindow {
                lastKey = KnownKey(pid: pid, windowID: window.id, element: axWindow, at: finished)
            } else {
                lastKey = nil
            }
            futile.clear(window.id)
        case .timedOut:
            lastKey = nil
            futile.recordMiss(window.id, now: finished)
        case .unreachable:
            lastKey = nil
            _ = unresponsive()
        case .abandoned:
            lastKey = nil
        }

        return .focused(PendingClick(track: ClickTrack(button: c.button, downPoint: c.point),
                                     pid: pid, windowID: window.id, kind: c.kind, isOwn: false,
                                     app: app, window: axWindow, scope: c.settings.raiseScope,
                                     previousFrontPID: c.frontPID,
                                     existingAtDown: Set(windows.map(\.id)),
                                     aboveAtDown: Self.idsAbove(window.id, in: windows, ignoring: c.ignored),
                                     ignored: c.ignored, result: result))
    }

    private static func idsAbove(_ target: UInt32, in windows: [WindowSnapshot], ignoring ignored: Set<UInt32>) -> Set<UInt32> {
        Set((WindowStack.windowsAbove(target, in: windows, ignoring: ignored) ?? []).map(\.id))
    }

    private func request(_ c: ClickContext, slowApp: Bool) -> FocusRequest {
        FocusRequest(method: c.settings.focusMethod,
                     timeoutMs: c.settings.activationTimeoutMs,
                     settleMs: c.settings.settleDelayMs,
                     raiseAll: c.settings.raiseScope == .allWindows,
                     hardDeadline: c.hardDeadline,
                     slowApp: slowApp)
    }

    /// Pencere numarasından Erişilebilirlik öğesine. Daha önce bulunan öğe tek mesajla doğrulanır;
    /// yoksa uygulamanın pencere listesi taranır (pencere başına bir mesaj).
    private func resolveWindow(app: AXUIElement, pid: pid_t, windowID: UInt32, deadline: TimeInterval)
        -> (lookup: AX.Lookup<AXUIElement>, firstRoundTrip: TimeInterval) {
        var firstRoundTrip: TimeInterval = 0
        guard WindowFocuser.now() < deadline else { return (.outOfTime, 0) }
        if let cached = windowCache[windowID], cached.pid == pid {
            let asked = WindowFocuser.now()
            let verified = AX.windowID(of: cached.element)
            firstRoundTrip = WindowFocuser.now() - asked
            switch verified {
            case .value(let wid) where wid == windowID:
                return (.value(cached.element), firstRoundTrip)
            case .failed(let error):
                return (.failed(error), firstRoundTrip)
            default:
                windowCache[windowID] = nil
            }
        }
        guard WindowFocuser.now() < deadline else { return (.outOfTime, firstRoundTrip) }
        var listRoundTrip: TimeInterval = 0
        let lookup = AX.window(of: app, withID: windowID, deadline: deadline, firstRoundTrip: &listRoundTrip)
        if case .value(let element) = lookup {
            AXUIElementSetMessagingTimeout(element, Self.axTimeout)
            if windowCache.count > 96 { windowCache.removeAll(keepingCapacity: true) }
            windowCache[windowID] = (pid, element)
        }
        return (lookup, max(firstRoundTrip, listRoundTrip))
    }

    private func isWindowControl(_ window: AXUIElement, at point: CGPoint, deadline: TimeInterval) -> Bool {
        for attribute in [kAXCloseButtonAttribute, kAXMinimizeButtonAttribute] {
            guard WindowFocuser.now() < deadline else { return false }
            guard let button = AX.element(window, attribute) else { continue }
            let remaining = deadline - WindowFocuser.now()
            guard remaining > 0 else { return false }
            // Bütçe azsa iki mesajlık yedeğe (konum + boyut) girilmez.
            guard let frame = AX.frame(of: button, allowFallback: remaining > 0.25) else { continue }
            if frame.contains(point) { return true }
        }
        return false
    }

    // MARK: TekTık'ın kendi penceresi

    /// Kendi sürecimize Erişilebilirlik çağrısı yapılmaz (bkz. `AX`); durum `OwnWindows` özetinden okunur,
    /// AppKit çağrıları ana iş parçacığına gönderilir. Hızlı yol (WindowServer çağrıları) burada da geçerlidir.
    private func activateOwn(_ c: ClickContext) -> Handling {
        let window = c.window
        let own = ownWindows.snapshot
        if own.isKey(window.id) { return .passed(.alreadyKey) }
        if own.isModal { return .passed(.modalDialog) }
        if own.isWindowControl(at: c.point) { return .passed(.windowControl) }
        if futile.isBlocked(window.id, now: c.started) { return .passed(.unfocusable) }

        let windows = WindowHitTest.onScreenWindows()
        if WindowStack.openMenu(in: windows, ignoring: c.ignored, persistent: persistentOverlays.value) != nil {
            return .passed(.menuOpen)
        }

        ownWindows.prepare(window.id)
        let target = FocusTarget(pid: window.pid, windowID: window.id, kind: c.kind, backend: .own(ownWindows))
        let result = focuser.focus(target, request(c, slowApp: false))
        switch result.outcome {
        case .confirmed: futile.clear(window.id)
        case .timedOut, .unreachable: futile.recordMiss(window.id, now: WindowFocuser.now())
        case .abandoned: break
        }
        return .focused(PendingClick(track: ClickTrack(button: c.button, downPoint: c.point),
                                     pid: window.pid, windowID: window.id, kind: c.kind, isOwn: true,
                                     app: nil, window: nil, scope: c.settings.raiseScope,
                                     previousFrontPID: c.frontPID,
                                     existingAtDown: Set(windows.map(\.id)),
                                     aboveAtDown: Self.idsAbove(window.id, in: windows, ignoring: c.ignored),
                                     ignored: c.ignored, result: result))
    }

    // MARK: Tıklama sonrası (PostClick kuyruğu)

    /// Tuş bırakıldıktan kısa süre sonra çalışır.
    ///  * Tıklama: hızlı yol pencere sırasına dokunmaz; pencereyi öne getirmeyi gerçek tıklama yapar.
    ///    Pencere hâlâ arkada kaldıysa (ve tıklamanın kendisi önüne yeni bir pencere açmadıysa) öne getirilir.
    ///  * Sürükleme: macOS pencereyi bilerek öne almadıysa etkinlik önceki uygulamaya geri verilir.
    private func postClickCheck(_ click: PendingClick) {
        guard PrivateAPI.frontmostPID() == click.pid else { return }
        let windows = WindowHitTest.onScreenWindows()

        if click.track.wasDrag {
            handBackAfterDrag(click, windows: windows)
            return
        }
        guard click.result.confirmed else { return }

        if click.isOwn {
            ownWindows.orderFrontIfStillFocused(click.windowID)
            return
        }

        // ("Tüm pencereler" seçiliyken uyumlu yol kullanılır; pencereler basış anında öne gelmiştir.)
        guard !click.result.raisedBeforeClick,
              PostClickPolicy.shouldRaise(target: click.windowID, targetPID: click.pid, windows: windows,
                                          aboveAtDown: click.aboveAtDown, ignoring: click.ignored),
              let window = click.window, stillFocused(click) else { return }
        AX.raise(window)
    }

    /// Uygulamanın anahtar penceresi hâlâ tıkladığımız pencere mi? (Tıklama başka bir pencereyi öne
    /// çıkardıysa onun üstüne çıkmak istemeyiz.)
    private func stillFocused(_ click: PendingClick) -> Bool {
        guard let app = click.app, case .value(let focused) = AX.focusedWindow(of: app) else { return false }
        if let window = click.window, CFEqual(focused, window) { return true }
        if case .value(let wid) = AX.windowID(of: focused) { return wid == click.windowID }
        return false
    }

    private func handBackAfterDrag(_ click: PendingClick, windows: [WindowSnapshot]) {
        guard click.kind == .otherApp, !click.result.raisedBeforeClick,
              let previous = click.previousFrontPID, previous != click.pid,
              PostClickPolicy.orderingWasSuppressed(target: click.windowID, targetPID: click.pid, windows: windows,
                                                    existingAtDown: click.existingAtDown, ignoring: click.ignored),
              let previousApp = NSRunningApplication(processIdentifier: previous),
              !previousApp.isTerminated, !previousApp.isHidden else { return }
        if var psn = PrivateAPI.psn(for: previous), let setFront = PrivateAPI.setFrontProcessWithOptions,
           setFront(&psn, 0, PrivateAPI.kCPSUserGenerated) == .success {
            return
        }
        previousApp.activate(options: [])
    }

    // MARK: Yardımcılar

    private func appInfo(for pid: pid_t) -> CachedApp {
        let uptime = WindowFocuser.now()
        if let cached = appCache[pid], uptime - cached.stamp < 15 { return cached }
        let app = NSRunningApplication(processIdentifier: pid)
        let info = CachedApp(bundleID: app?.bundleIdentifier,
                             name: app?.localizedName ?? "pid \(pid)",
                             activatable: app.map { $0.activationPolicy != .prohibited } ?? false,
                             stamp: uptime)
        if appCache.count > 128 { appCache.removeAll(keepingCapacity: true) }
        appCache[pid] = info
        return info
    }

    private static func modifiers(from flags: CGEventFlags) -> ModifierSet {
        var set: ModifierSet = []
        if flags.contains(.maskCommand) { set.insert(.command) }
        if flags.contains(.maskAlternate) { set.insert(.option) }
        if flags.contains(.maskControl) { set.insert(.control) }
        if flags.contains(.maskShift) { set.insert(.shift) }
        if flags.contains(.maskSecondaryFn) { set.insert(.function) }
        return set
    }
}

private final class RunLoopBox: @unchecked Sendable {
    var runLoop: CFRunLoop?
}

/// C geri çağrısı: dosya düzeyinde, hiçbir şey yakalamayan bir işlev olmak zorunda.
private func clickEngineTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                    refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    if let refcon {
        Unmanaged<ClickEngine>.fromOpaque(refcon).takeUnretainedValue().handle(type: type, event: event)
    }
    // Olay her zaman, değiştirilmeden yoluna devam eder.
    return Unmanaged.passUnretained(event)
}
