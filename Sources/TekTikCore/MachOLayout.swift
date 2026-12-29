import Foundation

/// Bir çalıştırılabilir dosyanın (Mach-O) dış yerleşiminin, derleme araçlarının ürettiği biçime TAM olarak
/// uyduğunu denetler. Dosya ÇALIŞTIRILMAZ; yalnızca başlığındaki baytlara bakılır.
///
/// Neden gerekli: kod imzası her işlemci dilimini kendi içinde mühürler ama dilimlerin dosya içindeki
/// YERİNİ mühürlemez. İmzalama anahtarı olmayan biri, gerçek ve imzalı bir sürümün dilimlerini alıp dosyayı
/// yeniden dizebilir: dilimi sayfa sınırına oturmayan bir konuma koyabilir ya da aynı işlemci için ikinci,
/// doğrulanmayan bir dilim ekleyebilir. İmza doğrulaması bunları kabul eder; ama böyle bir dosya açılmaz,
/// ve macOS 27.3'te çalıştırılmaya kalkıldığında çekirdeği çökerttiği ("offset not aligned to cshash
/// boundary") görülmüştür. Bu yüzden imza sağlam olsa bile yerleşimi olağan dışı olan paket kurulmaz.
public enum MachOLayout {
    public enum CPU: Equatable, Hashable, Sendable {
        case arm64
        case x86_64
    }

    private static let fatMagic: UInt32 = 0xCAFE_BABE          // dosyada büyük uçlu (big-endian)
    private static let machMagic64: UInt32 = 0xFEED_FACF       // dilimde küçük uçlu (little-endian)
    private static let cpuARM64: UInt32 = 0x0100_000C
    private static let cpuX86_64: UInt32 = 0x0100_0007
    /// Dilimler bu sınıra oturmalıdır (derleme araçları iki işlemci türü için de 16 KB kullanır; kod
    /// imzasının sayfa boyutu olan 4 KB'ın da katıdır).
    static let alignment = 0x4000

    /// Dosyanın içerdiği işlemci türleri; yerleşim olağan dışıysa `nil`.
    ///
    /// Kabul edilen yalnızca iki biçim vardır:
    ///  * tek dilimli 64 bit Mach-O (arm64 ya da x86_64),
    ///  * evrensel dosya: 1–2 dilim; her işlemci türü EN ÇOK bir kez; her dilim 16 KB sınırında başlar,
    ///    bir öncekinin bittiği yerden sonraki ilk sınırdadır (arada yalnızca hizalama boşluğu), 64 bit
    ///    Mach-O başlığı taşır ve başlığındaki işlemci türü dizindekiyle aynıdır; son dilim tam dosyanın
    ///    sonunda biter.
    public static func architectures(of data: Data) -> [CPU]? {
        guard data.count >= 32 else { return nil }
        if le32(data, 0) == machMagic64 {
            guard let cpu = cpu(le32(data, 4)) else { return nil }
            return [cpu]
        }
        guard be32(data, 0) == fatMagic, let count = be32(data, 4), (1...2).contains(count) else { return nil }
        let headerEnd = 8 + Int(count) * 20
        guard data.count >= headerEnd else { return nil }

        var found: [CPU] = []
        var previousEnd = headerEnd
        for index in 0..<Int(count) {
            let entry = 8 + index * 20
            guard let type = be32(data, entry), let subtype = be32(data, entry + 4),
                  let rawOffset = be32(data, entry + 8), let rawSize = be32(data, entry + 12),
                  let align = be32(data, entry + 16),
                  let cpu = cpu(type), !found.contains(cpu) else { return nil }
            let offset = Int(rawOffset), size = Int(rawSize)
            // Hizalama: bildirilen değer 4 KB–64 KB arasında olmalı; konum hem ona hem 16 KB'a oturmalı.
            guard (12...16).contains(align), offset % (1 << Int(align)) == 0, offset % alignment == 0 else { return nil }
            // Dilim, bir öncekinin (ya da başlığın) bittiği yerden sonraki İLK sınırda başlamalı.
            guard offset >= previousEnd, offset - previousEnd < alignment else { return nil }
            guard size >= 4096, offset + size <= data.count else { return nil }
            // Dilimin kendisi 64 bit Mach-O olmalı ve dizinle aynı işlemciyi bildirmeli.
            guard le32(data, offset) == machMagic64, le32(data, offset + 4) == type,
                  let innerSubtype = le32(data, offset + 8),
                  innerSubtype & 0x00FF_FFFF == subtype & 0x00FF_FFFF else { return nil }
            found.append(cpu)
            previousEnd = offset + size
        }
        // Son dilimden sonra tek bayt bile olmamalı.
        guard previousEnd == data.count else { return nil }
        return found
    }

    private static func cpu(_ type: UInt32?) -> CPU? {
        switch type {
        case cpuARM64: return .arm64
        case cpuX86_64: return .x86_64
        default: return nil
        }
    }

    private static func be32(_ data: Data, _ offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        let base = data.startIndex + offset
        return UInt32(data[base]) << 24 | UInt32(data[base + 1]) << 16 | UInt32(data[base + 2]) << 8 | UInt32(data[base + 3])
    }

    private static func le32(_ data: Data, _ offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        let base = data.startIndex + offset
        return UInt32(data[base]) | UInt32(data[base + 1]) << 8 | UInt32(data[base + 2]) << 16 | UInt32(data[base + 3]) << 24
    }
}
