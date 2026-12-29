import Foundation

// Güncelleme denetiminin saf (ağa ve AppKit'e dokunmayan) kısmı: sürüm karşılaştırma, GitHub sürüm
// yanıtını çözme, hangi adreslere güvenileceği ve ne zaman denetlenip ne zaman haber verileceği.

/// "1.2.3" biçiminde sürüm. Yalnızca noktalı sayılar kabul edilir; başta "v" olabilir.
/// "1.2" ile "1.2.0" eşittir. Ön sürüm ekleri ("1.2.0-beta") bilerek REDDEDİLİR: tanınmayan bir etiket
/// yüzünden yanlış bir güncelleme önermektense hiç önermemek daha güvenlidir.
public struct AppVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let components: [Int]

    public init?(_ string: String) {
        var text = Substring(string.trimmingCharacters(in: .whitespacesAndNewlines))
        if text.hasPrefix("v") || text.hasPrefix("V") { text = text.dropFirst() }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count) else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 9,
                  part.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }),
                  let number = Int(part) else { return nil }
            numbers.append(number)
        }
        while numbers.count > 1, numbers.last == 0 { numbers.removeLast() }
        components = numbers
    }

    public static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        let count = max(lhs.components.count, rhs.components.count)
        for index in 0..<count {
            let a = index < lhs.components.count ? lhs.components[index] : 0
            let b = index < rhs.components.count ? rhs.components[index] : 0
            if a != b { return a < b }
        }
        return false
    }

    /// En az üç bileşenle yazılır: "1.2" → "1.2.0".
    public var description: String {
        var padded = components
        while padded.count < 3 { padded.append(0) }
        return padded.map(String.init).joined(separator: ".")
    }
}

public struct ReleaseAsset: Equatable, Sendable {
    public let name: String
    public let url: URL
    /// GitHub'ın bildirdiği boyut (bayt). Yedek yoldan (API'siz) bulunan sürümlerde bilinmez.
    public let size: Int?
    /// GitHub'ın bildirdiği SHA-256 özeti (küçük harfli onaltılık), varsa.
    public let sha256: String?

    public init(name: String, url: URL, size: Int?, sha256: String?) {
        self.name = name
        self.url = url
        self.size = size
        self.sha256 = sha256
    }
}

public struct ReleaseInfo: Equatable, Sendable {
    public let version: AppVersion
    public let tag: String
    public let title: String
    public let notes: String
    public let pageURL: URL
    public let publishedAt: Date?
    /// Kendiliğinden kurulabilecek paket. Yoksa kullanıcı yalnızca sürüm sayfasına yönlendirilir.
    public let asset: ReleaseAsset?

    public init(version: AppVersion, tag: String, title: String, notes: String, pageURL: URL,
                publishedAt: Date?, asset: ReleaseAsset?) {
        self.version = version
        self.tag = tag
        self.title = title
        self.notes = notes
        self.pageURL = pageURL
        self.publishedAt = publishedAt
        self.asset = asset
    }
}

/// GitHub Releases'ı güncelleme kaynağı olarak kullanmanın kuralları.
public enum ReleaseFeed {
    public enum ParseError: Error, Equatable {
        /// Yanıt beklenen biçimde değil.
        case malformed
        /// Sürüm etiketi "1.2.3" biçiminde değil.
        case unrecognizedVersion(String)
    }

    /// Kurulum paketinin izin verilen en büyük boyutu (TekTık birkaç MB'tır; bu sınır kazara ya da
    /// kötü niyetle konmuş dev bir dosyanın indirilmesini önler).
    public static let maxAssetBytes = 200 * 1024 * 1024
    static let maxNotesLength = 20_000

    /// "sahip/depo" biçimini doğrular (GitHub'ın izin verdiği karakterlerle sınırlı).
    public static func isValidRepository(_ repository: String) -> Bool {
        let parts = repository.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        let owner = parts[0], name = parts[1]
        func allowed(_ text: Substring, extra: String) -> Bool {
            !text.isEmpty && text.unicodeScalars.allSatisfy { scalar in
                (scalar.value >= 48 && scalar.value <= 57) || (scalar.value >= 65 && scalar.value <= 90)
                    || (scalar.value >= 97 && scalar.value <= 122) || extra.unicodeScalars.contains(scalar)
            }
        }
        guard owner.count <= 39, allowed(owner, extra: "-"), !owner.hasPrefix("-"), !owner.hasSuffix("-") else { return false }
        guard name.count <= 100, allowed(name, extra: "-._"), name != ".", name != ".." else { return false }
        return true
    }

    /// En son yayımlanmış sürümü (taslak ve ön sürümler hariç) veren API adresi.
    public static func latestReleaseURL(repository: String) -> URL? {
        guard isValidRepository(repository) else { return nil }
        return URL(string: "https://api.github.com/repos/\(repository)/releases/latest")
    }

    /// Deponun sürümler sayfası (kendiliğinden kurulum mümkün olmadığında açılır).
    public static func releasesPageURL(repository: String) -> URL? {
        guard isValidRepository(repository) else { return nil }
        return URL(string: "https://github.com/\(repository)/releases/latest")
    }

    /// Adreslere gömülebilecek kadar sade bir ad mı? (Yalnızca harf, rakam, nokta, alt çizgi ve tire;
    /// "." ve ".." değil.) Etiketler ve paket adları için kullanılır.
    static func isPlainName(_ text: String) -> Bool {
        guard !text.isEmpty, text.utf8.count <= 200, text != ".", text != ".." else { return false }
        return text.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57) || (scalar.value >= 65 && scalar.value <= 90)
                || (scalar.value >= 97 && scalar.value <= 122) || scalar == "." || scalar == "_" || scalar == "-"
        }
    }

    /// Bir sürümün sayfası. Adres yanıttan ALINMAZ; doğrulanmış depo adı ve etiketten kurulur. Böylece
    /// yanıt ne derse desin "Sürüm Sayfası" düğmesi yalnızca bu deponun sayfasını açabilir.
    public static func releasePageURL(repository: String, tag: String) -> URL? {
        guard isValidRepository(repository), isPlainName(tag) else { return nil }
        return URL(string: "https://github.com/\(repository)/releases/tag/\(tag)")
    }

    /// Bir sürüme eklenmiş dosyanın indirme adresi; o da depo adı, etiket ve dosya adından kurulur.
    public static func assetURL(repository: String, tag: String, name: String) -> URL? {
        guard isValidRepository(repository), isPlainName(tag), isPlainName(name) else { return nil }
        return URL(string: "https://github.com/\(repository)/releases/download/\(tag)/\(name)")
    }

    /// Yedek yolda: yönlendirme hedefi bu deponun sürüm LİSTESİ mi? (GitHub, yayımlanmış sürümü olmayan
    /// depoda `/releases/latest` isteğini buraya yönlendirir; "güncelleme yok" demektir.)
    public static func isReleaseIndex(location: String, repository: String) -> Bool {
        guard isValidRepository(repository), let url = URL(string: location),
              url.scheme?.lowercased() == "https", url.host?.lowercased() == "github.com",
              url.user == nil, url.port == nil || url.port == 443, url.query == nil, url.fragment == nil else { return false }
        var path = url.path.lowercased()
        if path.utf8.last == 0x2F { path = String(path.dropLast()) }
        return Array(path.utf8) == Array("/\(repository)/releases".lowercased().utf8)
    }

    /// İndirme sırasında izin verilen sunucular: GitHub'ın kendisi ve dosyaları sunduğu alan adları.
    /// Yönlendirmeler yalnızca bu adreslere ve yalnızca HTTPS ile izlenir.
    public static func isTrustedDownloadURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(), !host.isEmpty,
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return false }
        return host == "github.com" || host == "githubusercontent.com" || host.hasSuffix(".githubusercontent.com")
    }

    /// API'ye ulaşılamadığında (istek sınırı, biçim değişikliği) kullanılan yedek yol: tarayıcıların da
    /// kullandığı `github.com/<depo>/releases/latest` adresi en son sürümün sayfasına yönlendirir. Bu işlev
    /// yönlendirme hedefinden sürümü çıkarır ve paketin bilinen adresini kurar. Boyut, özet ve notlar bu
    /// yoldan öğrenilemez; güvence yine imza doğrulamasıdır. Hedef bir sürüm sayfası değilse `nil` döner
    /// (depoda yayımlanmış sürüm yoksa GitHub `/releases` sayfasına yönlendirir).
    public static func releaseFromRedirect(location: String, repository: String, appName: String) -> ReleaseInfo? {
        guard isValidRepository(repository), let url = URL(string: location),
              url.scheme?.lowercased() == "https", url.host?.lowercased() == "github.com",
              url.user == nil, url.port == nil || url.port == 443, url.query == nil, url.fragment == nil else { return nil }
        let prefix = "/\(repository)/releases/tag/"
        let path = url.path   // yüzde kodlaması çözülmüş hâli
        guard path.lowercased().hasPrefix(prefix.lowercased()) else { return nil }
        let tag = String(path.dropFirst(prefix.count))
        guard isPlainName(tag), let version = AppVersion(tag),
              let page = releasePageURL(repository: repository, tag: tag),
              let asset = assetURL(repository: repository, tag: tag, name: "\(appName)-\(version).zip")
        else { return nil }
        return ReleaseInfo(version: version, tag: tag, title: tag, notes: "", pageURL: page, publishedAt: nil,
                           asset: ReleaseAsset(name: "\(appName)-\(version).zip", url: asset, size: nil, sha256: nil))
    }

    /// `releases/latest` yanıtını çözer. Taslak ya da ön sürümse `nil` döner.
    public static func parse(_ data: Data, repository: String, appName: String) throws -> ReleaseInfo? {
        guard isValidRepository(repository),
              let object = try? JSONSerialization.jsonObject(with: data),
              let json = object as? [String: Any],
              let tag = json["tag_name"] as? String else { throw ParseError.malformed }
        if (json["draft"] as? Bool) == true || (json["prerelease"] as? Bool) == true { return nil }
        guard let version = AppVersion(tag), isPlainName(tag) else { throw ParseError.unrecognizedVersion(String(tag.prefix(40))) }

        let rawTitle = (json["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var notes = ((json["body"] as? String) ?? "").replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if notes.count > maxNotesLength { notes = String(notes.prefix(maxNotesLength)) + "…" }

        // Sayfa adresi yanıttaki `html_url` alanından ALINMAZ (bkz. `releasePageURL`).
        guard let pageURL = releasePageURL(repository: repository, tag: tag) else { throw ParseError.malformed }

        var published: Date?
        if let text = json["published_at"] as? String {
            published = ISO8601DateFormatter().date(from: text)
        }

        return ReleaseInfo(version: version, tag: tag, title: rawTitle.isEmpty ? tag : String(rawTitle.prefix(200)),
                           notes: notes, pageURL: pageURL, publishedAt: published,
                           asset: pickAsset(json["assets"], repository: repository, tag: tag, appName: appName, version: version))
    }

    /// Kurulum paketini seçer: önce tam adı tutan ("TekTik-1.2.0.zip"), yoksa "TekTik…​.zip" biçimindeki tek dosya.
    ///
    /// İndirme adresi yanıttaki `browser_download_url` alanından ALINMAZ; depo adı, etiket ve dosya adından
    /// kurulur. Yanıt başka bir depoyu ya da "../" içeren bir yolu gösterse bile indirilen yer değişmez
    /// (asıl güvence yine imzadır; bu yalnızca neyin indirileceğini bizim belirlememizi sağlar).
    static func pickAsset(_ raw: Any?, repository: String, tag: String, appName: String, version: AppVersion) -> ReleaseAsset? {
        guard let list = raw as? [[String: Any]] else { return nil }
        var candidates: [ReleaseAsset] = []
        for item in list {
            guard let name = item["name"] as? String,
                  let size = (item["size"] as? NSNumber)?.intValue,
                  (item["state"] as? String ?? "uploaded") == "uploaded" else { continue }
            let lower = name.lowercased()
            guard lower.hasPrefix(appName.lowercased()), lower.hasSuffix(".zip"), size > 0, size <= maxAssetBytes,
                  let url = assetURL(repository: repository, tag: tag, name: name), isTrustedDownloadURL(url) else { continue }
            var digest: String?
            if let value = item["digest"] as? String, value.lowercased().hasPrefix("sha256:") {
                let hex = value.dropFirst(7).lowercased()
                if hex.count == 64, hex.unicodeScalars.allSatisfy({ ($0.value >= 48 && $0.value <= 57) || ($0.value >= 97 && $0.value <= 102) }) {
                    digest = hex
                }
            }
            candidates.append(ReleaseAsset(name: name, url: url, size: size, sha256: digest))
        }
        let exact = "\(appName)-\(version).zip".lowercased()
        if let match = candidates.first(where: { $0.name.lowercased() == exact }) { return match }
        // Belirsizlikte (birden çok aday) tahmin yürütme: kendiliğinden kurulum önerme.
        return candidates.count == 1 ? candidates[0] : nil
    }
}

/// Ne zaman denetlenir, ne zaman haber verilir.
public enum UpdateSchedule {
    /// Başarılı bir denetimden sonra bir sonrakine kadar beklenen süre.
    public static let checkInterval: TimeInterval = 24 * 3600
    /// Başarısız bir denemeden (ağ yok, GitHub yanıt vermedi) sonra yeniden denemeden önce beklenen süre.
    public static let retryInterval: TimeInterval = 3600
    /// "Daha sonra" dendiğinde yeniden hatırlatmadan önce beklenen süre.
    public static let remindInterval: TimeInterval = 24 * 3600

    public static func isCheckDue(now: Date, lastSuccess: Date?, lastAttempt: Date?) -> Bool {
        // Saat geri alınmışsa (kayıt gelecekte görünüyorsa) kaydı yok say.
        if let attempt = lastAttempt, attempt <= now, now.timeIntervalSince(attempt) < retryInterval { return false }
        if let success = lastSuccess, success <= now, now.timeIntervalSince(success) < checkInterval { return false }
        return true
    }

    /// Bulunan sürüm için kendiliğinden bildirim gösterilsin mi? (Elle denetimde bu süzgeç uygulanmaz.)
    public static func shouldAnnounce(latest: AppVersion, current: AppVersion, skipped: AppVersion?,
                                      postponedUntil: Date?, now: Date) -> Bool {
        guard latest > current else { return false }
        // Yalnızca tam olarak atlanan sürüm susturulur. (Yanlışlıkla ya da kötü niyetle yayımlanıp geri çekilen
        // çok yüksek numaralı bir sürüm atlandıysa, sonraki gerçek sürümler yine duyurulmalıdır.)
        if let skipped, latest == skipped { return false }
        if let until = postponedUntil, until > now, until.timeIntervalSince(now) <= remindInterval { return false }
        return true
    }
}
