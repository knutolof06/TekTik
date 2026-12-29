import AppKit
import ApplicationServices
import TekTikCore

/// Etkinleştirilecek pencere ve ona ulaşmanın yolu.
struct FocusTarget {
    enum Backend {
        /// Başka bir sürecin penceresi: Erişilebilirlik öğeleri üzerinden.
        /// `window`, uygulamanın AXWindows listesindeki karşılığıdır (sayfa/sheet gibi pencerelerde nil olabilir).
        case accessibility(app: AXUIElement, window: AXUIElement?)
        /// TekTık'ın kendi penceresi: AppKit'e yalnızca ana iş parçacığından dokunan köprü üzerinden.
        case own(OwnWindows)
    }

    let pid: pid_t
    let windowID: CGWindowID
    let kind: CandidateKind
    let backend: Backend
}

struct FocusRequest {
    let method: FocusMethod
    /// Etkinleşmenin doğrulanması için en uzun bekleme.
    let timeoutMs: Int
    /// Doğrulamadan sonra tıklamayı bırakmadan önce ek bekleme.
    let settleMs: Int
    /// Uygulamanın tüm pencereleri öne gelsin mi?
    let raiseAll: Bool
    /// Tıklamanın, ne olursa olsun, bırakılması gereken an (sistem çalışma süresi cinsinden).
    let hardDeadline: TimeInterval
    /// Uygulama Erişilebilirlik mesajlarına yavaş yanıt veriyor: çok mesajlı destek adımları atlanır.
    let slowApp: Bool
}

struct FocusResult {
    enum Outcome {
        /// Pencere anahtar oldu ve bu doğrulandı.
        case confirmed
        /// İstek gönderildi ama süre içinde doğrulanamadı.
        case timedOut
        /// Uygulama Erişilebilirlik mesajlarına yanıt vermedi.
        case unreachable
        /// İstek tamamlanamadı; beklemenin yararı olmadığı için tıklama hemen bırakıldı.
        case abandoned
    }

    let outcome: Outcome
    let latencyMs: Double
    let path: FocusPath
    /// Pencere, tıklamadan ÖNCE Erişilebilirlik üzerinden öne getirildi mi?
    let raisedBeforeClick: Bool

    var confirmed: Bool { outcome == .confirmed }
}

/// Bir pencereyi etkin uygulamanın anahtar penceresi yapar ve bunun GERÇEKTEN olduğunu doğrular.
///
/// AppKit bir fare basışının "ilk tıklama" olup olmadığına, olayı kuyruktan aldığı anda pencerenin
/// anahtar olup olmadığına bakarak karar verir. Bu yüzden tıklamayı bırakmadan önce hedef uygulamanın
/// kendisi "etkinim ve anahtar pencerem bu" diyene kadar beklenir.
///
/// İki yol vardır:
///  * Hızlı yol — WindowServer'a "bu süreç öne, bu pencere anahtar" denir (yabai/AutoRaise tekniği).
///    Pencere sırasını değiştirmez; pencereyi öne getirme işini, hemen ardından iletilen gerçek tıklama
///    macOS'in kendi kurallarıyla yapar (ör. arkadaki pencereden sürükleme başlatmak pencereyi öne fırlatmaz).
///    Yalnızca BAŞKA bir uygulamanın penceresi için işe yarar: zaten öndeki sürece "öne geç" demek
///    hiçbir olay üretmez.
///  * Uyumlu yol — belgelenmiş Erişilebilirlik çağrıları: pencereye AXMain + AXRaise, uygulamaya
///    `NSRunningApplication.activate`. (Pencere numarasını öğrenmek için tek bir özel çağrıya,
///    `_AXUIElementGetWindow`a dayanır.) Etkin uygulamanın arka plandaki pencereleri hep bu yolla alınır.
/// Hızlı yol sonuç vermezse kısa süre sonra uyumlu yol destek olur; bir uygulamada art arda destek
/// gerekirse o uygulama bir süreliğine doğrudan uyumlu yola alınır.
///
/// Yalnızca olay musluğu iş parçacığından kullanılır (iş parçacığı güvenli değildir).
final class WindowFocuser {
    private var health = FastPathHealth()
    /// "Anahtar pencere yap" kayıtları art arda iki FARKLI uygulamada gönderilemedi: sorun uygulamaya özgü
    /// değil. Her deneme bir tıklamayı macOS'in olağan "etkinleştiren tıklama"sına çevireceği için hızlı yol
    /// bu ana kadar hiçbir uygulamada denenmez. (Tek uygulamadaki hata yalnızca o uygulamayı uyumlu yola alır.)
    private let latchedUntil = Atomic<TimeInterval>(0)
    private var lastFrontOnlyPID: pid_t?
    private var postAccess: (granted: Bool, checkedAt: TimeInterval)?
    /// Bu etkinleştirme sırasında "hedef değil" olduğu görülen odaklı pencere ve hedefin sayfası olup olmadığı.
    private var mismatch: (element: AXUIElement, isSheetOfTarget: Bool)?

    /// Hızlı yol genel olarak askıda mı? (Her iş parçacığından okunabilir.)
    var isFastPathLatched: Bool { latchedUntil.value > Self.now() }

    /// Hızlı yol bu kadar sürede doğrulanmazsa Erişilebilirlik desteği devreye girer.
    private static let firstAssistAfter: TimeInterval = 0.055
    /// Uyumlu yolda uygulama bu kadar sürede öne geçmediyse ikinci kapıdan (AXFrontmost) istenir.
    private static let escalateAfter: TimeInterval = 0.015
    private static let reassertEvery: TimeInterval = 0.030
    private static let pollInterval: useconds_t = 1_500
    /// Etkin uygulamanın penceresi AXMain yanıtı döndüğünde zaten anahtardır; uzun beklemenin anlamı yok.
    private static let sameAppCap: TimeInterval = 0.06
    private static let postAccessTTL: TimeInterval = 3

    /// Bu hedef için hızlı yol denenecek mi?
    ///  * Etkin uygulamanın kendi penceresi için işe yaramaz (zaten öndeki sürece olay gitmez).
    ///  * "Tüm pencereler öne gelsin" seçiliyse uyumlu yol kullanılır: uygulama etkinleşirken tüm
    ///    pencerelerini öne getirmenin güvenilir yolu odur.
    func willUseFastPath(for target: FocusTarget, request: FocusRequest, now: TimeInterval) -> Bool {
        fastPathEligible(for: target, request: request, now: now)
            && !health.isDemoted(target.pid, now: now)
            && !health.needsTrial(pid: target.pid, windowID: target.windowID)
    }

    /// Uygulamanın sağlık kaydı dışındaki tüm koşullar.
    private func fastPathEligible(for target: FocusTarget, request: FocusRequest, now: TimeInterval) -> Bool {
        guard request.method == .fast, !request.raiseAll, target.kind == .otherApp,
              PrivateAPI.canFocusByWindowID, now >= latchedUntil.value else { return false }
        return canPostEvents(now: now)
    }

    func focus(_ target: FocusTarget, _ request: FocusRequest) -> FocusResult {
        let start = Self.now()
        var softCap = Double(request.timeoutMs) / 1000
        if target.kind == .sameApp { softCap = min(softCap, Self.sameAppCap) }
        let deadline = min(start + softCap, request.hardDeadline)

        var path: FocusPath = .compatible
        var usedFast = false
        var raised = false

        func result(_ outcome: FocusResult.Outcome) -> FocusResult {
            FocusResult(outcome: outcome, latencyMs: (Self.now() - start) * 1000, path: path, raisedBeforeClick: raised)
        }

        mismatch = nil
        let eligible = fastPathEligible(for: target, request: request, now: start)
            && !health.isDemoted(target.pid, now: start)
        // Hızlı yol bu pencerede art arda zaman aşımına uğradı: bu kez uyumlu yolu dene, sonucuna göre karar ver.
        let trial = eligible && health.needsTrial(pid: target.pid, windowID: target.windowID)

        if eligible, !trial {
            switch fastFocus(pid: target.pid, windowID: target.windowID) {
            case .sent:
                usedFast = true
                path = .fast
                lastFrontOnlyPID = nil
            case .notStarted:
                // Öne alma isteği gitmedi (ör. süreç az önce kapandı): hiçbir şey değişmedi, uyumlu yolla devam et.
                break
            case .frontOnly:
                // Uygulama öne geçti ama "anahtar pencere" kayıtları gitmedi. Bu durumda beklemek ya da
                // Erişilebilirlik çağrıları pencereyi anahtar yapamaz; gerçek tıklama macOS'in olağan
                // "etkinleştiren tıklama"sı olarak işini görür. Bekletmeden bırak.
                health.demote(target.pid, now: start)
                if let last = lastFrontOnlyPID, last != target.pid {
                    latchedUntil.value = start + FastPathHealth.demotionPeriod
                }
                lastFrontOnlyPID = target.pid
                path = .fast
                return result(.abandoned)
            }
        }

        var attempts = 0
        var lastAssert = start
        if !usedFast {
            if request.slowApp, case .accessibility = target.backend { return result(.abandoned) }
            switch compatibleFocus(target, attempt: 0, request: request) {
            case .done: raised = true
            case .unreachable: return result(.unreachable)
            case .outOfTime: return result(.timedOut)
            }
            attempts = 1
            lastAssert = Self.now()
        }

        var assisted = false
        var outcome: FocusResult.Outcome = .timedOut
        poll: while true {
            switch keyState(of: target, hardDeadline: request.hardDeadline) {
            case .key:
                outcome = .confirmed
                break poll
            case .unreachable:
                outcome = .unreachable
                break poll
            case .notYet:
                break
            }
            let current = Self.now()
            if current >= deadline { break }

            let wait: TimeInterval
            if usedFast, !assisted {
                wait = Self.firstAssistAfter
            } else if !usedFast, attempts == 1 {
                wait = Self.escalateAfter
            } else {
                wait = Self.reassertEvery
            }
            if current - lastAssert >= wait, !request.slowApp {
                if usedFast, !assisted {
                    switch activationProgress(of: target) {
                    case .pending:
                        // WindowServer uygulamayı öne aldı ama uygulama etkinleşmeyi henüz işlemedi: hızlı yol
                        // çalışıyor, uygulama yalnızca yavaş. Sıraya girecek Erişilebilirlik çağrıları onu
                        // hızlandırmaz; karışma ve hızlı yolun hanesine eksi yazma. Az sonra yeniden bak.
                        lastAssert = current - wait + Self.reassertEvery
                        usleep(Self.pollInterval)
                        continue
                    case .unreachable:
                        outcome = .unreachable
                        break poll
                    case .active:
                        if Self.now() >= request.hardDeadline { break poll }
                    }
                }
                switch compatibleFocus(target, attempt: attempts, request: request) {
                case .done:
                    raised = true
                case .unreachable:
                    outcome = .unreachable
                    break poll
                case .outOfTime:
                    break poll
                }
                attempts += 1
                if usedFast {
                    assisted = true
                    path = .assisted
                }
                lastAssert = Self.now()
            }
            usleep(Self.pollInterval)
        }

        let finished = Self.now()
        if usedFast {
            health.record(pid: target.pid, windowID: target.windowID, confirmed: outcome == .confirmed,
                          assisted: assisted, timedOut: outcome == .timedOut, now: finished)
        } else if trial {
            health.recordTrial(pid: target.pid, windowID: target.windowID,
                               confirmed: outcome == .confirmed, now: finished)
        }
        if outcome == .confirmed, request.settleMs > 0 {
            // Ek yerleşme süresi de mutlak üst sınıra tabidir.
            let settle = min(Double(request.settleMs) / 1000, request.hardDeadline - finished)
            if settle > 0 { usleep(useconds_t(settle * 1_000_000)) }
        }
        return result(outcome)
    }

    // MARK: Doğrulama

    private enum KeyState { case key, notYet, unreachable }

    /// Her Erişilebilirlik mesajından önce mutlak üst sınıra bakılır; yarım kalan denetim asla "anahtar" demez.
    private func keyState(of target: FocusTarget, hardDeadline: TimeInterval) -> KeyState {
        switch target.backend {
        case .own(let own):
            let snapshot = own.snapshot
            if snapshot.isKey(target.windowID) { return .key }
            return snapshot.isRejected(target.windowID) ? .unreachable : .notYet

        case .accessibility(let app, let window):
            // Ucuz, sunucu tarafı ön koşul: WindowServer hedef süreci öne aldı mı?
            guard PrivateAPI.frontmostPID() == target.pid else { return .notYet }
            guard Self.now() < hardDeadline else { return .notYet }
            // Uygulamanın kendi görüşü: anahtar pencerem hedef mi?
            switch AX.focusedWindow(of: app) {
            case .value(let focused):
                if let window, CFEqual(focused, window) {
                    // aynı öğe: pencere numarasını ayrıca sormaya gerek yok
                } else if let known = mismatch, CFEqual(known.element, focused) {
                    // Bu öğeye az önce bakıldı: hedef değil. Hedefe bağlı bir sayfa (sheet) ise anahtar
                    // pencere olarak o kalır; hedefin kendisi anahtar olamaz, sayfa yeterli kanıttır.
                    if !known.isSheetOfTarget { return .notYet }
                } else {
                    guard Self.now() < hardDeadline else { return .notYet }
                    switch AX.windowID(of: focused) {
                    case .value(let wid) where wid == target.windowID:
                        break
                    case .value:
                        var isSheet = false
                        if let window, Self.now() < hardDeadline,
                           let parent = AX.element(focused, kAXParentAttribute) {
                            isSheet = CFEqual(parent, window)
                        }
                        mismatch = (focused, isSheet)
                        if !isSheet { return .notYet }
                    case .failed(let error):
                        return AX.isUnreachable(error) ? .unreachable : .notYet
                    case .none, .outOfTime:
                        return .notYet
                    }
                }
            case .none, .outOfTime:
                return .notYet
            case .failed(let error):
                // Yanıt vermeyen ya da erişimi reddeden uygulamayı yoklamayı sürdürmenin anlamı yok.
                return AX.isUnreachable(error) ? .unreachable : .notYet
            }
            guard Self.now() < hardDeadline else { return .notYet }
            // …ve etkin miyim? (Etkin olmayan uygulama da son anahtar penceresini bildirebilir.)
            switch AX.isFrontmost(app) {
            case .value(true): return .key
            case .failed(let error): return AX.isUnreachable(error) ? .unreachable : .notYet
            default: return .notYet
            }
        }
    }

    private enum Progress { case pending, active, unreachable }

    /// Hızlı yol isteği gitti ama henüz doğrulanmadı: uygulama etkinleşmeyi işledi mi?
    /// WindowServer hedefi öne almadıysa etkinleştirme isteğinin kendisi kaybolmuştur; beklenecek bir şey yok.
    private func activationProgress(of target: FocusTarget) -> Progress {
        guard case .accessibility(let app, _) = target.backend else { return .active }
        guard PrivateAPI.frontmostPID() == target.pid else { return .active }
        switch AX.isFrontmost(app) {
        case .value(false): return .pending
        case .failed(let error) where AX.isUnreachable(error): return .unreachable
        default: return .active
        }
    }

    // MARK: Hızlı yol

    private enum FastSend { case sent, notStarted, frontOnly }

    private func canPostEvents(now: TimeInterval) -> Bool {
        if let cached = postAccess, now - cached.checkedAt < Self.postAccessTTL { return cached.granted }
        let granted = PrivateAPI.canPostEvents()
        postAccess = (granted, now)
        return granted
    }

    private func fastFocus(pid: pid_t, windowID: CGWindowID) -> FastSend {
        guard var psn = PrivateAPI.psn(for: pid),
              let setFront = PrivateAPI.setFrontProcessWithOptions,
              let post = PrivateAPI.postEventRecordTo else {
            return .notStarted
        }
        guard setFront(&psn, windowID, PrivateAPI.kCPSUserGenerated) == .success else {
            return .notStarted
        }

        // Hedef pencereye yöneltilmiş, tıklama sayılmayan (ekran dışı konumlu) bir "fare bas / bırak"
        // kayıt çifti: AppKit bunu aldığında pencereyi anahtar yapar.
        var bytes = [UInt8](repeating: 0, count: 0x100)
        bytes[0x04] = 0xf8
        bytes[0x3a] = 0x10
        withUnsafeBytes(of: windowID.littleEndian) { raw in
            for (index, byte) in raw.enumerated() { bytes[0x3c + index] = byte }
        }
        // Konum alanları = -1.000.000 (NaN yerine; NaN bazı Chrome PWA pencerelerini kapatıyordu).
        for offset in [0x14, 0x1c, 0x24, 0x2c] {
            bytes[offset] = 0x80
            bytes[offset + 1] = 0x84
            bytes[offset + 2] = 0x2e
            bytes[offset + 3] = 0xc1
        }
        bytes[0x08] = 0x01
        let down = post(&psn, &bytes)
        bytes[0x08] = 0x02
        let up = post(&psn, &bytes)
        return (down == .success && up == .success) ? .sent : .frontOnly
    }

    // MARK: Uyumlu yol

    private enum Step { case done, unreachable, outOfTime }

    private func compatibleFocus(_ target: FocusTarget, attempt: Int, request: FocusRequest) -> Step {
        switch target.backend {
        case .own(let own):
            own.requestKey(target.windowID, allWindows: request.raiseAll)
            return .done

        case .accessibility(let app, let window):
            // 1. Pencereyi uygulamanın anahtar penceresi yap (AppKit'te makeKeyAndOrderFront).
            if let window {
                let error = AX.setBool(window, kAXMainAttribute, true)
                if AX.isUnreachable(error) { return .unreachable }
                if Self.now() >= request.hardDeadline { return .outOfTime }
                if attempt == 0 || error != .success {
                    if AX.isUnreachable(AX.raise(window)) { return .unreachable }
                    if Self.now() >= request.hardDeadline { return .outOfTime }
                }
            }
            // 2. Uygulama henüz öne geçmediyse etkinleştir.
            guard PrivateAPI.frontmostPID() != target.pid else { return .done }
            let running = NSRunningApplication(processIdentifier: target.pid)
            if request.raiseAll {
                // AXFrontmost = tüm pencerelerle birlikte öne gel.
                if AX.isUnreachable(AX.setBool(app, kAXFrontmostAttribute, true)) { return .unreachable }
                if Self.now() >= request.hardDeadline { return .outOfTime }
            } else if attempt == 0 {
                // Yalnızca anahtar pencereyi (az önce seçtiğimizi) öne getirir.
                running?.activate(options: [])
            } else {
                // İlk istek sonuç vermedi (dönüş değerine güvenilmez; duruma bakılır): ikinci kapı.
                // AXFrontmost uygulamanın tüm pencerelerini öne getirir; bu yüzden yalnızca son çaredir.
                if AX.isUnreachable(AX.setBool(app, kAXFrontmostAttribute, true)) { return .unreachable }
                if Self.now() >= request.hardDeadline { return .outOfTime }
                running?.activate(options: [])
            }
            return .done
        }
    }

    static func now() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }
}
