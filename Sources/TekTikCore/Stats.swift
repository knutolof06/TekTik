import Foundation

/// Kullanım istatistikleri: kaç "ikinci tıklama"dan kurtulundu, etkinleştirme ne kadar sürdü.
public struct Stats: Codable, Equatable, Sendable {
    public var total: Int = 0
    /// "yyyy-MM-dd" -> o gün kurtarılan tıklama sayısı
    public var perDay: [String: Int] = [:]
    public var latencySumMs: Double = 0
    public var latencyCount: Int = 0
    public var timeouts: Int = 0
    public var firstUse: Date? = nil

    /// Kurtarılan her tıklama için varsayılan kazanç (ikinci tıklama + imleci yeniden hizalama).
    public static let secondsSavedPerClick: Double = 0.6
    public static let keepDays = 60

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        total = max(0, (try? c.decode(Int.self, forKey: .total)) ?? 0)
        perDay = (try? c.decode([String: Int].self, forKey: .perDay)) ?? [:]
        latencySumMs = (try? c.decode(Double.self, forKey: .latencySumMs)) ?? 0
        latencyCount = max(0, (try? c.decode(Int.self, forKey: .latencyCount)) ?? 0)
        timeouts = max(0, (try? c.decode(Int.self, forKey: .timeouts)) ?? 0)
        firstUse = try? c.decode(Date.self, forKey: .firstUse)
    }

    public static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    public mutating func record(at date: Date, latencyMs: Double, confirmed: Bool, calendar: Calendar = .current) {
        total += 1
        perDay[Self.dayKey(for: date, calendar: calendar), default: 0] += 1
        if confirmed, latencyMs.isFinite, latencyMs >= 0 {
            latencySumMs += latencyMs
            latencyCount += 1
        } else if !confirmed {
            timeouts += 1
        }
        if firstUse == nil { firstUse = date }
        prune(now: date, calendar: calendar)
    }

    public func count(on date: Date, calendar: Calendar = .current) -> Int {
        perDay[Self.dayKey(for: date, calendar: calendar)] ?? 0
    }

    public var averageLatencyMs: Double? {
        latencyCount > 0 ? latencySumMs / Double(latencyCount) : nil
    }

    public var secondsSaved: Double { Double(total) * Self.secondsSavedPerClick }

    /// Son `days` günün (bugün dahil, eskiden yeniye) günlük sayıları.
    public func lastDays(_ days: Int, endingAt date: Date, calendar: Calendar = .current) -> [(day: Date, count: Int)] {
        guard days > 0 else { return [] }
        let start = calendar.startOfDay(for: date)
        return (0..<days).reversed().compactMap { offset in
            guard let d = calendar.date(byAdding: .day, value: -offset, to: start) else { return nil }
            return (d, count(on: d, calendar: calendar))
        }
    }

    public mutating func prune(now: Date, calendar: Calendar = .current) {
        guard perDay.count > Self.keepDays,
              let cutoff = calendar.date(byAdding: .day, value: -Self.keepDays, to: calendar.startOfDay(for: now))
        else { return }
        let cutoffKey = Self.dayKey(for: cutoff, calendar: calendar)
        perDay = perDay.filter { $0.key >= cutoffKey }
    }
}

/// Bir pencerenin hangi yolla etkinleştirildiği.
public enum FocusPath: String, Sendable, Equatable {
    /// WindowServer üzerinden hızlı yol tek başına yetti.
    case fast
    /// Hızlı yol başlatıldı, Erişilebilirlik desteğiyle tamamlandı.
    case assisted
    /// Yalnızca belgelenmiş Erişilebilirlik çağrıları kullanıldı.
    case compatible
}

/// Tanılama günlüğünde tek satır.
public struct DiagnosticEntry: Identifiable, Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        /// Tıklamaya karışılmadı.
        case passed(PassReason)
        /// Pencere etkinleştirildi ve anahtar olduğu doğrulandı.
        case activated(latencyMs: Double, path: FocusPath)
        /// Etkinleştirme istendi ama süre içinde doğrulanamadı; tıklama yine de iletildi.
        case timedOut(latencyMs: Double, path: FocusPath)
    }

    public let id: UInt64
    public let date: Date
    public let appName: String
    public let windowID: UInt32
    public let outcome: Outcome

    public init(id: UInt64, date: Date, appName: String, windowID: UInt32, outcome: Outcome) {
        self.id = id
        self.date = date
        self.appName = appName
        self.windowID = windowID
        self.outcome = outcome
    }
}

/// Sabit kapasiteli halka tampon (en yeni kayıt sonda).
public struct RingBuffer<Element> {
    public private(set) var elements: [Element] = []
    public let capacity: Int

    public init(capacity: Int) {
        self.capacity = max(1, capacity)
        elements.reserveCapacity(self.capacity)
    }

    public mutating func append(_ element: Element) {
        if elements.count >= capacity {
            elements.removeFirst(elements.count - capacity + 1)
        }
        elements.append(element)
    }

    /// Son öğeyi yenisiyle değiştirir (boşsa ekler).
    public mutating func replaceLast(_ element: Element) {
        if elements.isEmpty {
            elements.append(element)
        } else {
            elements[elements.count - 1] = element
        }
    }

    public mutating func removeAll() { elements.removeAll(keepingCapacity: true) }
}
