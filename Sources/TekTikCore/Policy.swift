import Foundation
import CoreGraphics

/// Bir tuşun basılışından bırakılışına kadar imlecin ne kadar oynadığını izler.
/// "Bu bir tıklama mıydı, sürükleme mi?" sorusunu olay musluğunun kendi gördüğü olaylardan yanıtlar.
public struct ClickTrack: Sendable, Equatable {
    /// Bu kadar noktadan fazla oynama sürükleme sayılır (AppKit'in sürükleme eşiğinin biraz üstü).
    public static let dragThreshold: CGFloat = 5

    public let button: MouseButton
    public let downPoint: CGPoint
    public private(set) var maxDistance: CGFloat = 0

    public init(button: MouseButton, downPoint: CGPoint) {
        self.button = button
        self.downPoint = downPoint
    }

    public mutating func moved(to point: CGPoint) {
        let distance = hypot(point.x - downPoint.x, point.y - downPoint.y)
        if distance > maxDistance { maxDistance = distance }
    }

    public var wasDrag: Bool { maxDistance > Self.dragThreshold }
}

/// Anahtar yapılamayan pencereler için giderek uzayan "yeniden deneme" beklemesi.
/// İlk başarısızlık ucuzdur (pencere geçici olarak meşgul olabilir); yinelenirse pencere uzun süre rahat bırakılır.
public struct BackoffTable<Key: Hashable> {
    public static var steps: [TimeInterval] { [1, 8, 60, 600] }
    /// Bu kadar süre sorunsuz geçen kayıt unutulur.
    public static var memory: TimeInterval { 900 }

    private var entries: [Key: (until: TimeInterval, misses: Int)] = [:]

    public init() {}

    public var count: Int { entries.count }

    public func isBlocked(_ key: Key, now: TimeInterval) -> Bool {
        guard let entry = entries[key] else { return false }
        return entry.until > now
    }

    public func misses(_ key: Key) -> Int { entries[key]?.misses ?? 0 }

    public mutating func recordMiss(_ key: Key, now: TimeInterval) {
        // Uzun süre sorunsuz geçtiyse eski başarısızlıklar sayılmaz; baştan başla.
        if let entry = entries[key], now - entry.until > Self.memory { entries[key] = nil }
        let misses = (entries[key]?.misses ?? 0) + 1
        let step = Self.steps[min(misses, Self.steps.count) - 1]
        entries[key] = (now + step, misses)
        if entries.count > 64 { prune(now: now) }
    }

    public mutating func clear(_ key: Key) {
        entries[key] = nil
    }

    public mutating func prune(now: TimeInterval) {
        entries = entries.filter { $0.value.until + Self.memory > now }
    }
}

/// Hızlı yolun uygulama başına sağlık kaydı.
///
///  * "Hızlı yol tek başına yetmedi, Erişilebilirlik desteğiyle doğrulandı" sonucu aleyhe sayılır: art arda
///    birkaç kez destek gereken uygulama bir süreliğine doğrudan uyumlu yola alınır.
///  * Zaman aşımı tek başına hızlı yolun suçu sayılmaz (pencere hiçbir yolla anahtar olamıyor olabilir).
///    Ama AYNI pencerede art arda iki zaman aşımından sonra o pencere için bir kez uyumlu yol DENENİR:
///    işe yararsa uygulama uyumlu yola alınır, yaramazsa sayaç sıfırlanır ve hızlı yol yerinde kalır.
///    (Sayaç pencereye bağlıdır: anahtar olamayan bir pencere, uygulamanın sağlıklı pencerelerini etkilemez.)
///  * Yanıtsız uygulamalar hiç sayılmaz. Süre dolunca hızlı yol yeniden denenir.
public struct FastPathHealth: Sendable {
    public static let demoteAfter = 3
    public static let trialAfterTimeouts = 2
    public static let demotionPeriod: TimeInterval = 600

    private var streak: [Int32: Int] = [:]
    private var timeouts: [UInt32: (pid: Int32, count: Int)] = [:]
    private var demotedUntil: [Int32: TimeInterval] = [:]

    public init() {}

    public func isDemoted(_ pid: Int32, now: TimeInterval) -> Bool {
        (demotedUntil[pid] ?? 0) > now
    }

    /// Bu pencerenin sıradaki etkinleştirmesi, deneme olarak uyumlu yolla mı yapılmalı?
    public func needsTrial(pid: Int32, windowID: UInt32) -> Bool {
        guard let entry = timeouts[windowID], entry.pid == pid else { return false }
        return entry.count >= Self.trialAfterTimeouts
    }

    /// Hızlı yolla başlatılan bir etkinleştirmenin sonucu.
    public mutating func record(pid: Int32, windowID: UInt32, confirmed: Bool, assisted: Bool,
                                timedOut: Bool = false, now: TimeInterval) {
        if timedOut {
            let previous = timeouts[windowID].flatMap { $0.pid == pid ? $0.count : nil } ?? 0
            timeouts[windowID] = (pid, previous + 1)
            trim(now: now)
            return
        }
        guard confirmed else { return }
        timeouts[windowID] = nil
        if !assisted {
            streak[pid] = nil
            return
        }
        let value = (streak[pid] ?? 0) + 1
        if value >= Self.demoteAfter {
            demote(pid, now: now)
        } else {
            streak[pid] = value
        }
        trim(now: now)
    }

    /// Deneme amaçlı uyumlu yol etkinleştirmesinin sonucu.
    public mutating func recordTrial(pid: Int32, windowID: UInt32, confirmed: Bool, now: TimeInterval) {
        timeouts[windowID] = nil
        if confirmed { demote(pid, now: now) }
    }

    /// Uygulamayı bir süreliğine doğrudan uyumlu yola alır.
    public mutating func demote(_ pid: Int32, now: TimeInterval) {
        streak[pid] = nil
        timeouts = timeouts.filter { $0.value.pid != pid }
        demotedUntil[pid] = now + Self.demotionPeriod
    }

    private mutating func trim(now: TimeInterval) {
        if demotedUntil.count > 64 { demotedUntil = demotedUntil.filter { $0.value > now } }
        if streak.count > 64 { streak.removeAll() }
        if timeouts.count > 64 { timeouts.removeAll() }
    }
}

/// Menü düzeyinde (101) sürekli duran üçüncü taraf katman pencerelerini gerçek menülerden ayırır.
/// Düzenli aralıklarla ekrandaki menü düzeyi pencereler bildirilir; kesintisiz olarak `threshold`
/// gözlem boyunca görülen pencere "kalıcı" sayılır ve açık menü denetiminde hesaba katılmaz.
public struct OverlayAging: Sendable {
    public let threshold: Int
    private var ages: [UInt32: Int] = [:]

    public init(threshold: Int = 15) {
        self.threshold = max(1, threshold)
    }

    @discardableResult
    public mutating func observe(_ visible: Set<UInt32>) -> Set<UInt32> {
        ages = ages.filter { visible.contains($0.key) }
        for id in visible { ages[id, default: 0] += 1 }
        return persistent
    }

    public var persistent: Set<UInt32> {
        Set(ages.filter { $0.value >= threshold }.keys)
    }
}

/// Tıklama bittikten sonra pencere sırasına dair kararlar.
public enum PostClickPolicy {
    /// Tıklanan pencere hâlâ başka pencerelerin arkındaysa öne getirilmeli mi? İki koşul birden gerekir:
    ///  * Önündeki pencerelerin TÜMÜ basış anında da önündeydi. Önüne sonradan geçen bir pencere varsa
    ///    (tıklamanın açtığı yeni ileti penceresi, iletişim kutusu) dokunulmaz.
    ///  * Tıklamanın pencereyi hiç öne almadığının kanıtı var: basış anında önünde olan BAŞKA bir uygulamanın
    ///    penceresi hâlâ önünde. Önünde yalnızca kendi uygulamasının pencereleri varsa, onları tıklamanın
    ///    kendisi öne çıkarmış olabilir (yardımcı pencere, denetçi); üstlerine çıkılmaz.
    public static func shouldRaise(target: UInt32, targetPID: Int32, windows: [WindowSnapshot],
                                   aboveAtDown: Set<UInt32>, ignoring ignored: Set<UInt32>) -> Bool {
        guard let obstructors = WindowStack.obstructors(of: target, in: windows, ignoring: ignored),
              !obstructors.isEmpty,
              obstructors.allSatisfy({ aboveAtDown.contains($0.id) }),
              let above = WindowStack.windowsAbove(target, in: windows, ignoring: ignored) else { return false }
        return above.contains { $0.pid != targetPID && aboveAtDown.contains($0.id) }
    }

    /// Bir sürüklemeden sonra: macOS pencereyi bilerek öne ALMADIYSA (arka plandaki pencereden dosya,
    /// metin vb. sürükleme) uygulamayı etkin bırakmak yanlış olur; etkinlik önceki uygulamaya geri verilir.
    ///
    /// Kanıt: basış anında da var olan, BAŞKA bir uygulamaya ait bir pencere hâlâ hedefin önünde. macOS
    /// pencereyi öne almış olsaydı (başlık çubuğundan taşıma, kaydırma çubuğu, metin seçimi) bu mümkün
    /// olmazdı. Hedef uygulamanın kendi pencereleri (yardımcı pencere, sekmenin taşındığı pencere) kanıt
    /// sayılmaz; sürükleme hedef uygulamada yeni bir pencere açtıysa (sekmeyi dışarı sürükleme) hiç dokunulmaz.
    public static func orderingWasSuppressed(target: UInt32, targetPID: Int32, windows: [WindowSnapshot],
                                             existingAtDown: Set<UInt32>, ignoring ignored: Set<UInt32>) -> Bool {
        guard let above = WindowStack.windowsAbove(target, in: windows, ignoring: ignored) else { return false }
        let openedByDrag = windows.contains {
            $0.pid == targetPID && $0.layer == 0 && $0.isVisible && !ignored.contains($0.id)
                && !existingAtDown.contains($0.id)
        }
        if openedByDrag { return false }
        return above.contains { $0.pid != targetPID && existingAtDown.contains($0.id) }
    }
}

/// Pencere başlık çubuğu düğmeleri.
public enum WindowControls {
    /// Kapat / küçült düğmeleri pencerenin üst kenarından en çok bu kadar aşağıda olabilir.
    public static let titleStripHeight: CGFloat = 60

    public static func isInTitleStrip(_ point: CGPoint, windowBounds: CGRect) -> Bool {
        windowBounds.contains(point) && point.y - windowBounds.minY < titleStripHeight
    }
}
