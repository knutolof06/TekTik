import Foundation

/// Açılmış bir uygulama paketinin içinde, imza mührünün kapsamadığı hiçbir şey olmadığını denetler.
///
/// İmza doğrulaması tek başına bunu sağlamaz: macOS'in mühür kuralları bazı adları bilerek kapsam dışı
/// bırakır (`.DS_Store`, `PkgInfo`, `locversion.plist`) ve boş klasörleri hiç kaydetmez. Böyle adlarla
/// pakete eklenen dosyalar imzayı bozmadan içeri girebilirdi. Burada kural tersinden kurulur: pakette
/// yalnızca mührün (CodeResources) adını saydığı dosyalar, ana çalıştırılabilir dosya, Info.plist ve
/// mührün kendisi bulunabilir; klasörler de yalnızca bunlara giden yollardır.
///
/// Not: TekTık'ın paketinde iç içe kod (framework, yardımcı uygulama) yoktur. Bir gün eklenirse mühür
/// onların içindeki dosyaları tek tek saymaz; bu denetim o zaman genişletilmelidir (yayın betiği paketi
/// yayımlamadan önce aynı denetimden geçirdiği için bu, yayın anında fark edilir).
public enum BundleContents {
    public struct Listing: Equatable, Sendable {
        /// Paket köküne göre yollar, ham baytlarıyla ("Contents/Info.plist").
        public var files: [[UInt8]] = []
        public var directories: [[UInt8]] = []
        /// Düz dosya ya da klasör olmayan her şey (sembolik bağ, aygıt…).
        public var others: [[UInt8]] = []

        public init(files: [[UInt8]] = [], directories: [[UInt8]] = [], others: [[UInt8]] = []) {
            self.files = files
            self.directories = directories
            self.others = others
        }
    }

    /// Klasör ağacını, adları ham baytlarıyla ve sembolik bağları izlemeden listeler.
    public static func list(_ root: URL, limit: Int = 20_000) -> Listing? {
        let descriptor = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        var listing = Listing()
        var count = 0
        guard walk(descriptor, prefix: [], into: &listing, count: &count, limit: limit, depth: 0) else { return nil }
        return listing
    }

    /// `descriptor`'ı devralır ve kapatır.
    private static func walk(_ descriptor: Int32, prefix: [UInt8], into listing: inout Listing,
                             count: inout Int, limit: Int, depth: Int) -> Bool {
        guard depth < 64, let handle = fdopendir(descriptor) else {
            close(descriptor)
            return false
        }
        defer { closedir(handle) }
        while true {
            // readdir hem klasör bittiğinde hem hata olduğunda boş döner; hata "liste tamam" sayılmamalı
            // (yoksa okunamayan kısımdaki mühür dışı bir dosya gözden kaçardı).
            errno = 0
            guard let entry = readdir(handle) else {
                if errno != 0 { return false }
                break
            }
            let length = Int(entry.pointee.d_namlen)
            let name: [UInt8] = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: UInt8.self, capacity: length) { Array(UnsafeBufferPointer(start: $0, count: length)) }
            }
            if name == [0x2E] || name == [0x2E, 0x2E] { continue }
            count += 1
            guard count <= limit else { return false }
            let path = prefix.isEmpty ? name : prefix + [0x2F] + name
            var info = stat()
            var cName = name.map { CChar(bitPattern: $0) }
            cName.append(0)
            guard fstatat(dirfd(handle), cName, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return false }
            switch info.st_mode & S_IFMT {
            case S_IFREG:
                listing.files.append(path)
            case S_IFDIR:
                listing.directories.append(path)
                let child = openat(dirfd(handle), cName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0, walk(child, prefix: path, into: &listing, count: &count, limit: limit, depth: depth + 1) else { return false }
            default:
                listing.others.append(path)
            }
        }
        return true
    }

    /// Mührün (`Contents/_CodeSignature/CodeResources`) adını saydığı dosyalar, paket köküne göre.
    public static func sealedPaths(codeResources data: Data) -> Set<[UInt8]>? {
        guard let object = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let plist = object as? [String: Any], let files = plist["files2"] as? [String: Any] else { return nil }
        return Set(files.keys.map { Array("Contents/".utf8) + Array($0.utf8) })
    }

    /// Mührün kapsamadığı ilk öğenin yolu; her şey yerindeyse `nil`.
    public static func firstUnexpected(in listing: Listing, sealed: Set<[UInt8]>, executable: String) -> String? {
        func text(_ path: [UInt8]) -> String { String(decoding: path, as: UTF8.self) }
        if let other = listing.others.first { return text(other) }
        var allowed = sealed
        allowed.insert(Array("Contents/Info.plist".utf8))
        allowed.insert(Array("Contents/MacOS/".utf8) + Array(executable.utf8))
        allowed.insert(Array("Contents/_CodeSignature/CodeResources".utf8))
        for file in listing.files where !allowed.contains(file) { return text(file) }
        // İzin verilen klasörler: izin verilen bir dosyaya giden yolun parçaları.
        var folders = Set<[UInt8]>()
        for file in allowed {
            var path = file[...]
            while let slash = path.lastIndex(of: 0x2F) {
                path = path[..<slash]
                if !folders.insert(Array(path)).inserted { break }
            }
        }
        for directory in listing.directories where !folders.contains(directory) { return text(directory) }
        return nil
    }
}
