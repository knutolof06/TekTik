import Foundation
import Compression

/// Güncelleme paketini (zip) açmak için küçük, katı bir okuyucu.
///
/// İndirilen paket, imzası doğrulanana kadar GÜVENİLMEZ veridir ve imza ancak paket açıldıktan sonra
/// doğrulanabilir. Bu yüzden açma işi genel amaçlı bir araca bırakılmaz; burada yalnızca TekTık'ın kendi
/// paketinde bulunan şeylere izin verilir:
///  * yalnızca düz dosyalar ve klasörler (sembolik bağ, aygıt vb. YOK),
///  * her yol tek bir kök klasörün (`TekTik.app`) altında; "..", mutlak yol, ters eğik çizgi YOK
///    (adlar yazı birimi olarak değil BAYT olarak ayrıştırılır ve bileşen bileşen oluşturulur),
///  * büyük/küçük harf ya da Unicode biçimi farkıyla aynı yere düşen iki kayıt YOK,
///  * şifreleme, çok parçalı arşiv, zip64 YOK; boyutlar sınırlı.
/// Böylece açma sırasında hedef klasörün dışına yazmak mümkün olmaz.
public struct ZipArchive {
    public struct Entry: Equatable, Sendable {
        /// Adın okunabilir hâli (iletiler için). Dosya sistemi işlemleri `nameBytes` ile yapılır.
        public let name: String
        /// Adın arşivdeki ham baytları.
        public let nameBytes: [UInt8]
        public let isDirectory: Bool
        /// 0: sıkıştırılmamış, 8: deflate.
        public let method: Int
        public let compressedSize: Int
        public let uncompressedSize: Int
        public let localHeaderOffset: Int
        /// Unix izin bitleri (arşiv Unix'te oluşturulmadıysa 0).
        public let mode: Int
    }

    public enum Failure: Error, Equatable {
        case notAZip
        case unsupported(String)
        case unsafeEntry(String)
        case tooLarge
        case corrupt(String)
    }

    public static let maxEntries = 5_000
    public static let maxTotalBytes = 300 * 1024 * 1024
    /// Bir adın en büyük uzunluğu (bayt) ve en çok kaç bileşenden oluşabileceği. Gerçek paket 4 düzey
    /// derinliktedir; sınırsız derinlik küçük bir arşivle yüz binlerce klasör açtırabilir ve silinemeyecek
    /// kadar uzun yollar üretebilirdi.
    public static let maxNameBytes = 400
    public static let maxDepth = 16
    /// Açma sırasında oluşturulabilecek en çok klasör sayısı.
    public static let maxDirectories = 2_000

    public let entries: [Entry]
    private let data: Data
    private let directoryOffset: Int

    public init(data: Data) throws {
        self.data = data
        let count = data.count
        guard count >= 22 else { throw Failure.notAZip }

        // Arşiv sonu kaydını bul: yorumu tam olarak dosyanın sonunda biten kayıt geçerlidir.
        var end: Int?
        var position = count - 22
        let lowest = max(0, count - 22 - 0xFFFF)
        while position >= lowest {
            if Self.u32(data, position) == 0x0605_4b50, Self.u16(data, position + 20) == count - position - 22 {
                end = position
                break
            }
            position -= 1
        }
        guard let eocd = end else { throw Failure.notAZip }
        guard Self.u16(data, eocd + 4) == 0, Self.u16(data, eocd + 6) == 0 else { throw Failure.unsupported("çok parçalı arşiv") }
        let total = Self.u16(data, eocd + 10)
        guard Self.u16(data, eocd + 8) == total else { throw Failure.unsupported("çok parçalı arşiv") }
        let size = Self.u32(data, eocd + 12), offset = Self.u32(data, eocd + 16)
        guard total != 0xFFFF, size != 0xFFFF_FFFF, offset != 0xFFFF_FFFF else { throw Failure.unsupported("zip64") }
        guard total <= Self.maxEntries else { throw Failure.tooLarge }
        guard offset + size <= eocd else { throw Failure.corrupt("dizin sınır dışında") }
        directoryOffset = offset

        var parsed: [Entry] = []
        var cursor = offset
        var totalBytes = 0
        for _ in 0..<total {
            guard cursor + 46 <= offset + size, Self.u32(data, cursor) == 0x0201_4b50 else { throw Failure.corrupt("dizin kaydı") }
            let madeBy = Self.u16(data, cursor + 4), flags = Self.u16(data, cursor + 8), method = Self.u16(data, cursor + 10)
            let compressed = Self.u32(data, cursor + 20), uncompressed = Self.u32(data, cursor + 24)
            let nameLength = Self.u16(data, cursor + 28), extraLength = Self.u16(data, cursor + 30), commentLength = Self.u16(data, cursor + 32)
            let external = Self.u32(data, cursor + 38), local = Self.u32(data, cursor + 42)
            let next = cursor + 46 + nameLength + extraLength + commentLength
            guard next <= offset + size else { throw Failure.corrupt("dizin kaydı") }
            guard flags & 0x1 == 0, flags & 0x40 == 0 else { throw Failure.unsupported("şifreli kayıt") }
            guard compressed != 0xFFFF_FFFF, uncompressed != 0xFFFF_FFFF, local != 0xFFFF_FFFF else { throw Failure.unsupported("zip64") }
            guard method == 0 || method == 8 else { throw Failure.unsupported("sıkıştırma yöntemi \(method)") }
            let start = data.startIndex + cursor + 46
            let nameBytes = [UInt8](data[start..<start + nameLength])
            guard let name = String(bytes: nameBytes, encoding: .utf8), !name.isEmpty, Array(name.utf8) == nameBytes else {
                throw Failure.unsafeEntry("okunamayan ad")
            }
            let mode = (madeBy >> 8) == 3 ? (external >> 16) & 0xFFFF : 0
            let kind = mode & 0xF000
            guard kind == 0 || kind == 0x8000 || kind == 0x4000 else { throw Failure.unsafeEntry(name) }
            let isDirectory = nameBytes.last == 0x2F
            if isDirectory || kind == 0x4000 {
                guard isDirectory, kind != 0x8000, uncompressed == 0 else { throw Failure.unsafeEntry(name) }
            }
            totalBytes += uncompressed
            guard totalBytes <= Self.maxTotalBytes else { throw Failure.tooLarge }
            parsed.append(Entry(name: name, nameBytes: nameBytes, isDirectory: isDirectory, method: method, compressedSize: compressed,
                                uncompressedSize: uncompressed, localHeaderOffset: local, mode: mode))
            cursor = next
        }
        entries = parsed
    }

    /// Bir kaydın adını güvenli yol bileşenlerine ayırır; güvenli değilse `nil`.
    ///
    /// Ayrıştırma BAYT düzeyinde yapılır. Swift'in `Character` (yazı birimi) görünümü burada kullanılamaz:
    /// "/" işareti kendisini izleyen bir birleştirici işaretle tek yazı birimine kaynaşır ve ayraç olarak
    /// görülmez; o zaman ".." gibi bileşenler süzgeçten kaçar. Dosya sistemi ise yalnızca baytlara bakar.
    public static func safeComponents(_ name: String) -> [String]? {
        componentBytes(Array(name.utf8))?.map { String(decoding: $0, as: UTF8.self) }
    }

    static func componentBytes(_ raw: [UInt8]) -> [[UInt8]]? {
        var bytes = raw[...]
        if bytes.last == 0x2F { bytes = bytes.dropLast() }
        guard !bytes.isEmpty, raw.count <= maxNameBytes else { return nil }
        var parts: [[UInt8]] = []
        for slice in bytes.split(separator: 0x2F, omittingEmptySubsequences: false) {
            let part = Array(slice)
            // "." ve ".." yok; ".." ile BAŞLAYAN adlar da yok (macOS çekirdeği "..namedfork" adını yol içinde
            // özel yorumlar; böyle bir klasör yol üzerinden okunamaz ve silinemez).
            guard !part.isEmpty, part.count <= 255, part != [0x2E], !part.starts(with: [0x2E, 0x2E]) else { return nil }
            guard parts.count < maxDepth else { return nil }
            // Denetim karakterleri (NUL dahil), DEL ve ters eğik çizgi yok. Bölme baytla yapıldığı için
            // bileşenin içinde "/" kalamaz; yine de açıkça reddet.
            guard !part.contains(where: { $0 < 0x20 || $0 == 0x7F || $0 == 0x5C || $0 == 0x2F }) else { return nil }
            // Geçerli UTF-8 olmalı ve çözülüp yeniden kodlandığında aynı baytları vermeli.
            guard let text = String(bytes: part, encoding: .utf8), Array(text.utf8) == part else { return nil }
            parts.append(part)
        }
        return parts
    }

    /// Doğrulanmış bir kayıt: yol bileşenleri ham baytlarıyla.
    private struct Planned {
        let entry: Entry
        let components: [[UInt8]]
    }

    /// Tüm kayıtların `root/` altında, güvenli ve çakışmasız olduğunu doğrular.
    public func validate(root: String) throws {
        _ = try plan(root: root)
    }

    private func plan(root: String) throws -> [Planned] {
        guard !entries.isEmpty else { throw Failure.corrupt("boş arşiv") }
        let rootBytes = Array(root.utf8)
        var planned: [Planned] = []
        // Dosya sistemi büyük/küçük harfe ve Unicode biçimine duyarsızdır: aynı yere düşen kayıtları reddet.
        // Anahtarlar bileşen DİZİSİ olarak tutulur (birleştirilmiş metin yine yazı birimi tuzağına düşerdi).
        // Bu yalnızca bir ön süzgeçtir: dosya sisteminin kendi eşleme kuralları (ör. "ß" = "ss") burada tam
        // taklit edilemez. Kesin hakem açma sırasındaki dosya sistemidir: `extract`, kendi oluşturmadığı bir
        // adla karşılaşırsa durur.
        var seen = Set<[String]>()
        var files = Set<[String]>()
        // Her klasör yolu tek bir yazımla geçmeli ("Contents" ile "contents" aynı klasöre karışmasın).
        var spelling: [[String]: [[UInt8]]] = [:]
        for entry in entries {
            guard let parts = Self.componentBytes(entry.nameBytes), parts[0] == rootBytes,
                  entry.isDirectory == (entry.nameBytes.last == 0x2F) else { throw Failure.unsafeEntry(entry.name) }
            let key = parts.map { String(decoding: $0, as: UTF8.self).precomposedStringWithCanonicalMapping.lowercased() }
            guard seen.insert(key).inserted else { throw Failure.unsafeEntry(entry.name) }
            if !entry.isDirectory { files.insert(key) }
            let depth = entry.isDirectory ? parts.count : parts.count - 1
            if depth > 0 {
                for length in 1...depth {
                    let prefix = Array(key[..<length]), exact = Array(parts[..<length])
                    if let known = spelling[prefix] {
                        guard known == exact else { throw Failure.unsafeEntry(entry.name) }
                    } else {
                        spelling[prefix] = exact
                    }
                }
            }
            planned.append(Planned(entry: entry, components: parts))
        }
        // Bir dosya, başka bir kaydın üst klasörü olamaz.
        for key in seen where key.count > 1 {
            for length in 1..<key.count {
                guard !files.contains(Array(key[..<length])) else { throw Failure.unsafeEntry(key.joined(separator: "/")) }
            }
        }
        guard !files.isEmpty else { throw Failure.corrupt("dosya yok") }
        return planned
    }

    /// Arşivi `directory` içine açar ve `directory/root` adresini döndürür. `directory` var olmalı,
    /// `directory/root` var OLMAMALIDIR. Yalnızca düz dosya ve klasör oluşturulur.
    ///
    /// Her bileşen, üst klasörün AÇIK tanıtıcısına göre ve ham baytlarıyla oluşturulur (`mkdirat`/`openat`);
    /// yol metni birleştirilip yeniden yorumlanmaz. Böylece ayrıştırıcıda bir hata olsa bile tek bir bileşen
    /// birden çok yol öğesi gibi davranamaz, sembolik bağ izlenmez, var olan hiçbir şeyin üzerine yazılmaz
    /// (ne dosyanın ne klasörün: bu açmanın kendi oluşturmadığı bir adla karşılaşılırsa durulur) ve adlar
    /// arşivdeki bayt dizilimiyle (Unicode biçimi değişmeden) diske geçer; imza mührü bunu gerektirir.
    /// Başarısız olursa yarım açılmış ağaç silinir.
    @discardableResult
    public func extract(to directory: URL, root: String) throws -> URL {
        let planned = try plan(root: root)
        // Yol uzunluğu sistem sınırının (1024) altında kalmalı: daha uzun yollar oluşturulabilir ama
        // yol üzerinden silinemez.
        let longest = planned.map(\.entry.nameBytes.count).max() ?? 0
        guard directory.path.utf8.count + 1 + longest < 1_000 else { throw Failure.unsafeEntry("yol çok uzun") }
        let base = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard base >= 0 else { throw Failure.corrupt("hedef klasör açılamadı") }
        defer { close(base) }
        let rootBytes = Array(root.utf8)
        guard Self.withName(rootBytes, { mkdirat(base, $0, 0o755) }) == 0 else { throw Failure.corrupt("hedef zaten var") }
        do {
            try write(planned, base: base, rootBytes: rootBytes)
        } catch {
            Self.removeTree(in: base, name: rootBytes)
            throw error
        }
        return directory.appendingPathComponent(root, isDirectory: true)
    }

    private func write(_ planned: [Planned], base: Int32, rootBytes: [UInt8]) throws {
        // Kök klasörün izinleri umask'tan bağımsız olmalı.
        let rootDescriptor = Self.withName(rootBytes) { openat(base, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
        guard rootDescriptor >= 0 else { throw Failure.corrupt("hedef klasör açılamadı") }
        let rootReady = fchmod(rootDescriptor, 0o755) == 0
        close(rootDescriptor)
        guard rootReady else { throw Failure.corrupt("hedef klasör açılamadı") }

        // Bu açmanın oluşturduğu klasörler, tam bayt yollarıyla. Bir klasör ya bu kümededir ya da ŞİMDİ
        // oluşturulur; "zaten var" yanıtı, dosya sisteminin başka yazımlı bir adı aynı saydığı anlamına
        // gelir ve reddedilir.
        var created: Set<[[UInt8]]> = [[rootBytes]]
        for item in planned {
            let parents = item.entry.isDirectory ? item.components : Array(item.components.dropLast())
            var current = dup(base)
            guard current >= 0 else { throw Failure.corrupt("hedef klasör açılamadı") }
            defer { close(current) }
            for (index, component) in parents.enumerated() {
                let path = Array(parents[...index])
                var isNew = false
                if !created.contains(path) {
                    guard created.count < Self.maxDirectories else { throw Failure.tooLarge }
                    guard Self.withName(component, { mkdirat(current, $0, 0o755) }) == 0 else { throw Failure.unsafeEntry(item.entry.name) }
                    created.insert(path)
                    isNew = true
                }
                let next = Self.withName(component) { openat(current, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
                guard next >= 0 else { throw Failure.corrupt(item.entry.name) }
                close(current)
                current = next
                if isNew, fchmod(current, 0o755) != 0 { throw Failure.corrupt(item.entry.name) }   // umask'tan bağımsız
            }
            guard !item.entry.isDirectory, let leaf = item.components.last else { continue }
            let contents = try contentsOf(item.entry)
            let mode: mode_t = item.entry.mode & 0o100 != 0 ? 0o755 : 0o644
            let file = Self.withName(leaf) { openat(current, $0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode) }
            guard file >= 0 else { throw Failure.unsafeEntry(item.entry.name) }
            defer { close(file) }
            let complete = contents.withUnsafeBytes { buffer -> Bool in
                var offset = 0
                while offset < buffer.count {
                    let written = Darwin.write(file, buffer.baseAddress! + offset, buffer.count - offset)
                    if written < 0 && errno == EINTR { continue }
                    guard written > 0 else { return false }
                    offset += written
                }
                return true
            }
            guard complete, fchmod(file, mode) == 0 else { throw Failure.corrupt(item.entry.name) }
        }
    }

    /// `parent` tanıtıcısına göre `name` adlı ağacı siler. Yol metni kullanmaz; bu yüzden yol uzunluğundan
    /// ve özel adlardan etkilenmez, sembolik bağları izlemez.
    static func removeTree(in parent: Int32, name: [UInt8], depth: Int = 0) {
        let descriptor = withName(name) { openat(parent, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
        if descriptor >= 0 {
            if depth < 64, let handle = fdopendir(descriptor) {
                var children: [[UInt8]] = []
                while let entry = readdir(handle) {
                    let length = Int(entry.pointee.d_namlen)
                    let child: [UInt8] = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                        pointer.withMemoryRebound(to: UInt8.self, capacity: length) { Array(UnsafeBufferPointer(start: $0, count: length)) }
                    }
                    if child != [0x2E], child != [0x2E, 0x2E] { children.append(child) }
                }
                for child in children where withName(child, { unlinkat(dirfd(handle), $0, 0) }) != 0 {
                    removeTree(in: dirfd(handle), name: child, depth: depth + 1)
                }
                closedir(handle)
            } else {
                close(descriptor)
            }
        }
        _ = withName(name) { unlinkat(parent, $0, AT_REMOVEDIR) }
    }

    /// Ham baytları C dizgisi olarak verir (bileşenlerde NUL bulunmadığı önceden doğrulanmıştır).
    private static func withName<R>(_ bytes: [UInt8], _ body: (UnsafePointer<CChar>) -> R) -> R {
        var name = bytes.map { CChar(bitPattern: $0) }
        name.append(0)
        return name.withUnsafeBufferPointer { body($0.baseAddress!) }
    }

    /// Bir dosya kaydının açılmış içeriği.
    public func contentsOf(_ entry: Entry) throws -> Data {
        let header = entry.localHeaderOffset
        guard header + 30 <= directoryOffset, Self.u32(data, header) == 0x0403_4b50 else { throw Failure.corrupt(entry.name) }
        let nameLength = Self.u16(data, header + 26), extraLength = Self.u16(data, header + 28)
        let nameStart = data.startIndex + header + 30
        guard header + 30 + nameLength + extraLength <= directoryOffset,
              data[nameStart..<nameStart + nameLength].elementsEqual(entry.nameBytes) else {
            // Yerel başlıktaki ad dizindekinden farklıysa arşiv bilerek tutarsız kurulmuştur.
            throw Failure.unsafeEntry(entry.name)
        }
        let start = header + 30 + nameLength + extraLength
        guard start + entry.compressedSize <= directoryOffset else { throw Failure.corrupt(entry.name) }
        let payload = data[(data.startIndex + start)..<(data.startIndex + start + entry.compressedSize)]
        if entry.method == 0 {
            guard entry.compressedSize == entry.uncompressedSize else { throw Failure.corrupt(entry.name) }
            return Data(payload)
        }
        guard entry.uncompressedSize > 0 else { return Data() }
        guard !payload.isEmpty else { throw Failure.corrupt(entry.name) }
        var output = Data(count: entry.uncompressedSize)
        let expected = entry.uncompressedSize
        let written: Int = output.withUnsafeMutableBytes { destination in
            payload.withUnsafeBytes { source in
                guard let to = destination.bindMemory(to: UInt8.self).baseAddress,
                      let from = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(to, expected, from, source.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == expected else { throw Failure.corrupt(entry.name) }
        return output
    }

    // MARK: Küçük uçlu (little-endian) okuma; sınır dışı okuma 0 döndürmez, çağıranlar sınırı önceden denetler.

    private static func u16(_ data: Data, _ offset: Int) -> Int {
        guard offset >= 0, offset + 2 <= data.count else { return -1 }
        let base = data.startIndex + offset
        return Int(data[base]) | Int(data[base + 1]) << 8
    }

    private static func u32(_ data: Data, _ offset: Int) -> Int {
        guard offset >= 0, offset + 4 <= data.count else { return -1 }
        let base = data.startIndex + offset
        return Int(data[base]) | Int(data[base + 1]) << 8 | Int(data[base + 2]) << 16 | Int(data[base + 3]) << 24
    }
}
