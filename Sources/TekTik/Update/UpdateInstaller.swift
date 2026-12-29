import AppKit
import CryptoKit
import TekTikCore

/// Güncellemeyi indirir, açar, doğrular ve çalışan paketin yerine koyar.
///
/// Sıra bilerek katıdır; her adım bir öncekinin güvenmediği şeyi doğrular:
///  1. indir      — yalnızca HTTPS ve GitHub'ın alan adları; boyut (biliniyorsa) GitHub'ın bildirdiğiyle aynı olmalı
///  2. özet       — GitHub bir SHA-256 özeti bildirdiyse tutmalı (aktarım bozulmasına karşı)
///  3. aç         — `ZipArchive`: yalnızca `TekTik.app/` altında düz dosya ve klasörler
///  4. imza       — mühür sağlam VE çalışan TekTık'ın kendi imza gereksinimini karşılıyor (asıl güvence)
///  5. içerik     — pakette mührün adını saymadığı tek bir dosya ya da klasör yok (`BundleContents`);
///                  program dosyasının yerleşimi derleme araçlarının ürettiği biçimde (`MachOLayout`)
///  6. kimlik     — paket kimliği aynı, sürüm gerçekten daha yeni ve duyurulan sürümle aynı, bu işlemcide çalışır
///  7. yerine koy — aynı birimde paketin tamamı yer değiştirir (tek adımda; olmazsa eski dışarı, yeni içeri);
///                  yerindeki paket yeniden doğrulanır, sorun olursa eskisi geri konur
/// Herhangi biri başarısızsa kurulu uygulamaya dokunulmaz.
enum UpdateInstaller {
    static let appName = "TekTik"
    static var bundleName: String { appName + ".app" }

    /// Hatalar metin taşımaz; ne olduğunu taşır. Metne, gösterilirken ve o anki dilde çevrilir
    /// (`UpdateController.describe`).
    enum Failure: Error, Equatable {
        case notInstallable(LocationProblem)
        case download(DownloadProblem)
        case sizeMismatch
        case digestMismatch
        /// Paket açılamadı; `nil`: dosya okunamadı.
        case archive(ZipArchive.Failure?)
        case signature(CodeSignature.Failure)
        /// İmza sağlam ama pakette mührün kapsamadığı bir öğe var (yolu).
        case unexpectedContent(String)
        case wrongApp
        /// Paket bu Mac'in işlemcisinde çalışmaz.
        case wrongArchitecture
        case versionMismatch(found: String)
        case notNewer(found: String)
        case needsNewerSystem(String)
        case replace(String)
        /// Yer değiştirme yarıda kaldı ve geri alınamadı: eski (sağlam) paket verilen adreste duruyor.
        case stranded(URL)
        case cancelled

        /// Paketin kendisine güvenilemediğini gösteren hatalar (aktarım ya da yer sorunu değil). Bu durumda
        /// kullanıcı aynı paketi elle kurmaya YÖNLENDİRİLMEZ.
        var isTrustFailure: Bool {
            switch self {
            case .archive, .signature, .unexpectedContent, .wrongApp, .versionMismatch, .notNewer: return true
            default: return false
            }
        }

        /// Sürüm kaydı bayatlamış olabilir (paket yeniden yüklenmiş ya da kaldırılmış): yeniden denemeden
        /// önce GitHub'a bir daha sormaya değer.
        var suggestsStaleRelease: Bool {
            switch self {
            case .sizeMismatch, .digestMismatch, .download(.status): return true
            default: return false
            }
        }

        /// Yeniden denemekle değişmeyecek, bu Mac'e özgü uyumsuzluk (sistem eski ya da işlemci farklı).
        var isIncompatibility: Bool {
            switch self {
            case .needsNewerSystem, .wrongArchitecture: return true
            default: return false
            }
        }
    }

    enum DownloadProblem: Equatable {
        case badAddress
        case untrustedRedirect
        case status(Int)
        case incomplete
        case noAsset
        /// Sistemin kendi (yerelleştirilmiş) açıklaması.
        case system(String)
    }

    enum LocationProblem: Error, Sendable {
        /// Paket olarak çalışmıyor (ör. `swift run`).
        case notABundle
        /// macOS uygulamayı geçici, salt okunur bir kopyadan çalıştırıyor (indirildiği yerden açılmış).
        case translocated
        /// Bulunduğu klasöre yazılamıyor.
        case notWritable
        /// Geçici (ad-hoc) imzalı ya da imzasız: hiçbir güncelleme "aynı imzacıdan" sayılamaz.
        case unsignedBuild
        /// Kaynaktan, yayımlanan sürümlerinkinden başka bir kimlikle derlenmiş: resmî paketler bu kopyanın
        /// imzasını taşımaz (doğrulama her seferinde "başka kaynak" derdi). Güncelleme: yeniden derlemek.
        case sourceBuild

        /// Bu kopya paketi yerine koyamaz ama İNDİRİP DOĞRULAYABİLİR mi? (Kimliği sağlam, yalnızca yeri
        /// uygun değil.) Öyleyse doğrulanmış paket elle taşınmak üzere İndirilenler'e konur; değilse
        /// (kimlik yok) doğrulama yapılamaz ve yalnızca sürüm sayfası gösterilebilir.
        var canStillVerify: Bool {
            switch self {
            case .translocated, .notWritable: return true
            case .notABundle, .unsignedBuild, .sourceBuild: return false
            }
        }
    }

    struct Installed: Sendable {
        let destination: URL
        /// Artık gerekmeyen kalıntılar (eski paket, çalışma klasörü). Eski süreç kapanırken silinir.
        let cleanup: [URL]
    }

    struct Prepared: Sendable {
        /// Doğrulanmış yeni paket (çalışma klasörünün içinde).
        let appURL: URL
        let workDirectory: URL
        let version: AppVersion
    }

    // MARK: Ön koşullar

    /// Çalışan paket kendiliğinden güncellenebilir mi? Güncellenebilirse paketin adresi döner.
    static func installLocation() -> Result<URL, LocationProblem> {
        let bundle = Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL
        guard bundle.pathExtension == "app", Bundle.main.bundleIdentifier != nil else { return .failure(.notABundle) }
        if bundle.path.contains("/AppTranslocation/") { return .failure(.translocated) }
        let parent = bundle.deletingLastPathComponent()
        let readOnly = (try? parent.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) ?? false
        guard !readOnly, access(parent.path, W_OK) == 0, access(bundle.path, W_OK) == 0 else { return .failure(.notWritable) }
        return .success(bundle)
    }

    static func identity() -> Result<CodeSignature.Identity, LocationProblem> {
        guard let own = CodeSignature.own(), !own.isAdHoc else { return .failure(.unsignedBuild) }
        // Derleme betiği, imzası yayın kimliğiyle aynı olmayan derlemeleri işaretler.
        if Bundle.main.object(forInfoDictionaryKey: "TekTikSourceBuild") as? Bool == true { return .failure(.sourceBuild) }
        return .success(own)
    }

    /// Bu süreçte çalışabilecek işlemci dilimleri. Çevrilerek (Rosetta ile) çalışan bir süreç için Mac'in
    /// asıl işlemcisi arm64'tür; yalnızca arm64 içeren bir paket de orada çalışır.
    static var runnableCPUs: [MachOLayout.CPU] {
        #if arch(arm64)
        return [.arm64]
        #else
        var translated: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let isTranslated = sysctlbyname("sysctl.proc_translated", &translated, &size, nil, 0) == 0 && translated == 1
        return isTranslated ? [.x86_64, .arm64] : [.x86_64]
        #endif
    }

    // MARK: İndir + aç + doğrula

    /// Paketi indirir ve doğrular; kurulu uygulamaya DOKUNMAZ.
    ///
    /// Yalnızca imza kimliği şarttır; kopyanın yeri yazılabilir olmasa da (ya da macOS onu geçici bir
    /// kopyadan çalıştırsa da) indirip doğrulamak mümkündür. Yerine koyup koyamayacağına `install` bakar.
    static func prepare(release: ReleaseInfo, asset: ReleaseAsset, current: AppVersion,
                        download: Download, progress: @escaping @Sendable (Double) -> Void,
                        verifying: @escaping @Sendable () -> Void = {}) async throws -> Prepared {
        var destination: URL?
        if case .success(let url) = installLocation() { destination = url }
        let own: CodeSignature.Identity
        switch identity() {
        case .success(let value): own = value
        case .failure(let problem): throw Failure.notInstallable(problem)
        }
        if let size = asset.size, size <= 0 || size > ReleaseFeed.maxAssetBytes { throw Failure.sizeMismatch }
        guard ReleaseFeed.isTrustedDownloadURL(asset.url) else { throw Failure.download(.badAddress) }

        let work = try makeWorkDirectory(near: destination)
        do {
            let zip = work.appendingPathComponent("update.zip")
            try await download.fetch(asset.url, expectedSize: asset.size, to: zip, progress: progress)
            verifying()
            let prepared = try verifyArchive(at: zip, in: work, identity: own, expectedSize: asset.size,
                                             expectedSHA256: asset.sha256, expectedVersion: release.version, newerThan: current)
            try? FileManager.default.removeItem(at: zip)
            return prepared
        } catch {
            try? FileManager.default.removeItem(at: work)
            throw error
        }
    }

    /// İndirilmiş (ya da yerelde üretilmiş) bir zip'i açar ve doğrular.
    /// - Parameters:
    ///   - expectedVersion: Paketin taşıması gereken sürüm (duyurulan sürüm); `nil` ise denetlenmez.
    ///   - newerThan: Paket bundan yeni olmalı; `nil` ise denetlenmez (yayın betiğinin kendi paketini sınaması).
    static func verifyArchive(at zip: URL, in work: URL, identity own: CodeSignature.Identity,
                              expectedSize: Int? = nil, expectedSHA256: String? = nil,
                              expectedVersion: AppVersion?, newerThan current: AppVersion?) throws -> Prepared {
        let data: Data
        do { data = try Data(contentsOf: zip, options: .mappedIfSafe) } catch { throw Failure.archive(nil) }
        guard data.count <= ReleaseFeed.maxAssetBytes else { throw Failure.sizeMismatch }
        if let expectedSize, data.count != expectedSize { throw Failure.sizeMismatch }
        if let expectedSHA256 {
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard digest == expectedSHA256.lowercased() else { throw Failure.digestMismatch }
        }

        let extracted = work.appendingPathComponent("new", isDirectory: true)
        let app: URL
        do {
            try FileManager.default.createDirectory(at: extracted, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            app = try ZipArchive(data: data).extract(to: extracted, root: bundleName)
        } catch let failure as ZipArchive.Failure {
            throw Failure.archive(failure)
        } catch {
            throw Failure.archive(.corrupt(error.localizedDescription))
        }

        // Program dosyasının yerleşimi olağan mı? İmza her işlemci dilimini kendi içinde mühürler ama dilimlerin
        // dosyadaki yerini mühürlemez: gerçek, imzalı dilimler yeniden dizilerek açılmayan (ve macOS çekirdeğini
        // çökertebilen) bir dosya üretilebilir ve imza doğrulaması bunu kabul eder. Bu denetim dosyayı
        // ÇALIŞTIRMAZ; yalnızca başlığını okur. İmza denetiminden ÖNCE yapılır.
        let executableURL = app.appendingPathComponent("Contents/MacOS/\(appName)")
        guard let binary = try? Data(contentsOf: executableURL, options: .mappedIfSafe) else { throw Failure.wrongApp }
        guard let processors = MachOLayout.architectures(of: binary) else {
            throw Failure.unexpectedContent("Contents/MacOS/\(appName)")
        }

        // Asıl güvence: mühür sağlam ve imzacı biziz.
        if case .failure(let failure) = CodeSignature.verify(bundleAt: app, satisfies: own.requirement) {
            throw Failure.signature(failure)
        }

        // İmza doğrulandı: Info.plist, çalıştırılabilir dosya ve mührün adını saydığı her dosya bizden.
        // Yine de yanlış paketi (başka uygulama, eski sürüm) kurma.
        guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any],
              let identifier = info["CFBundleIdentifier"] as? String, identifier == Bundle.main.bundleIdentifier,
              let executable = info["CFBundleExecutable"] as? String, executable == appName,
              FileManager.default.isExecutableFile(atPath: app.appendingPathComponent("Contents/MacOS/\(executable)").path),
              let versionText = info["CFBundleShortVersionString"] as? String, let version = AppVersion(versionText) else {
            throw Failure.wrongApp
        }
        // Mührün ADINI SAYMADIĞI hiçbir şey olmamalı: imza kuralları .DS_Store, PkgInfo gibi adları ve boş
        // klasörleri kapsamaz; onlar imzayı bozmadan pakete eklenebilirdi.
        guard let seal = try? Data(contentsOf: app.appendingPathComponent("Contents/_CodeSignature/CodeResources")),
              let sealed = BundleContents.sealedPaths(codeResources: seal),
              let listing = BundleContents.list(app) else {
            throw Failure.unexpectedContent("_CodeSignature/CodeResources")
        }
        if let stray = BundleContents.firstUnexpected(in: listing, sealed: sealed, executable: executable) {
            throw Failure.unexpectedContent(stray)
        }
        // Bu Mac'te çalışmayan bir paket, çalışan kopyanın yerine konmamalı.
        guard processors.contains(where: runnableCPUs.contains) else { throw Failure.wrongArchitecture }
        if let expectedVersion, version != expectedVersion { throw Failure.versionMismatch(found: version.description) }
        if let current, version <= current { throw Failure.notNewer(found: version.description) }
        if let minimum = info["LSMinimumSystemVersion"] as? String, let required = AppVersion(minimum) {
            let os = ProcessInfo.processInfo.operatingSystemVersion
            if let running = AppVersion("\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"), required > running {
                throw Failure.needsNewerSystem(minimum)
            }
        }
        return Prepared(appURL: app, workDirectory: work, version: version)
    }

    // MARK: Yerine koy

    /// Doğrulanmış paketi çalışan paketin yerine koyar. Başarısız olursa eski paket yerinde kalır.
    ///
    /// Eski paket hemen SİLİNMEZ: çalışan süreç hâlâ odur ve kimliği o dosyalara bağlıdır. Dönen `cleanup`
    /// listesi, süreç kapanırken (son adım olarak) `cleanUp` ile temizlenir.
    static func install(_ prepared: Prepared) throws -> Installed {
        let destination: URL
        switch installLocation() {
        case .success(let url): destination = url
        case .failure(let problem): throw Failure.notInstallable(problem)
        }
        guard case .success(let own) = identity() else { throw Failure.notInstallable(.unsignedBuild) }
        // "Daha yeni" ölçütü DİSKTEKİ pakettir, çalışan sürecin belleğindeki sürüm değil: paket bu süreç
        // çalışırken (ör. komut satırından) zaten güncellendiyse, üzerine daha eski bir sürüm konmamalı.
        if let info = NSDictionary(contentsOf: destination.appendingPathComponent("Contents/Info.plist")) as? [String: Any],
           let text = info["CFBundleShortVersionString"] as? String, let onDisk = AppVersion(text), prepared.version <= onDisk {
            throw Failure.notNewer(found: prepared.version.description)
        }

        // Kurulu paketin İÇİNE asla yazılmaz (yarım güncellenmiş, imzası bozuk bir paket bırakmamak ve macOS'in
        // "uygulama yönetimi" korumasına takılmamak için). Bunun yerine paketin TAMAMI yer değiştirir; bunun
        // için yeni paket hedefle aynı birimde olmalıdır.
        let parent = destination.deletingLastPathComponent()
        var staged = prepared.appURL
        var cleanup = [prepared.workDirectory]
        var copied: URL?
        if !sameVolume(staged, parent) {
            let copy = parent.appendingPathComponent(".\(appName)-yeni-\(UUID().uuidString.prefix(8)).app", isDirectory: true)
            do {
                try FileManager.default.copyItem(at: staged, to: copy)
            } catch {
                try? FileManager.default.removeItem(at: copy)
                throw Failure.replace(error.localizedDescription)
            }
            if case .failure(let failure) = CodeSignature.verify(bundleAt: copy, satisfies: own.requirement) {
                try? FileManager.default.removeItem(at: copy)
                throw Failure.signature(failure)
            }
            staged = copy
            copied = copy
        }
        // Yeni paket hâlâ `staged` adresindeyken başarısız olan yollar: hedef birime alınan kopyayı (varsa) sil.
        func abandon(_ failure: Failure) -> Failure {
            if let copied { try? FileManager.default.removeItem(at: copied) }
            return failure
        }
        // Finder ve LaunchServices paketin değiştiğini görsün (yalnızca klasörün tarihi; içerik değişmez).
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: staged.path)

        // 1. yol — tek sistem çağrısıyla iki klasörün yerini değiştir: hedef hiçbir an boş kalmaz ve süreç tam
        //    o anda ölse bile yarım durum oluşmaz. Başarılıysa ESKİ paket artık `staged` adresindedir.
        // 2. yol — dosya sistemi ya da sistem buna izin vermezse: eskiyi kenara al, yeniyi yerine koy.
        let swapped = renamex_np(staged.path, destination.path, UInt32(RENAME_SWAP)) == 0
        var aside = staged
        if !swapped {
            if sameVolume(prepared.workDirectory, parent) {
                aside = prepared.workDirectory.appendingPathComponent("eski", isDirectory: true).appendingPathComponent(bundleName, isDirectory: true)
                try? FileManager.default.createDirectory(at: aside.deletingLastPathComponent(), withIntermediateDirectories: true)
            } else {
                aside = parent.appendingPathComponent(".\(appName)-eski-\(UUID().uuidString.prefix(8)).app", isDirectory: true)
            }
            guard rename(destination.path, aside.path) == 0 else { throw abandon(.replace(String(cString: strerror(errno)))) }
            guard rename(staged.path, destination.path) == 0 else {
                let moveError = errno
                // Eskisini hemen geri koy. Bu da olmazsa eski paket kenarda kalır: SİLME, yerini bildir.
                guard rename(aside.path, destination.path) == 0 else { throw Failure.stranded(aside) }
                throw abandon(.replace(String(cString: strerror(moveError))))
            }
        }
        // Yerine konan paketi bir kez daha doğrula; beklenmedik biçimde geçersizse eskisini geri getir.
        if case .failure(let failure) = CodeSignature.verify(bundleAt: destination, satisfies: own.requirement) {
            if swapped {
                guard renamex_np(staged.path, destination.path, UInt32(RENAME_SWAP)) == 0 else { throw Failure.stranded(aside) }
            } else {
                guard rename(destination.path, staged.path) == 0, rename(aside.path, destination.path) == 0 else {
                    throw Failure.stranded(aside)
                }
            }
            throw abandon(.signature(failure))
        }
        // Eski paket `aside` adresinde. Çalışma klasörünün dışındaysa ayrıca temizlenmeli.
        if !aside.path.hasPrefix(prepared.workDirectory.path + "/") { cleanup.append(aside) }
        return Installed(destination: destination, cleanup: cleanup)
    }

    /// Kurulumdan kalanları bir kez, sessizce siler (silinemezse bırakır; geçici klasörü sistem temizler).
    /// Yalnızca eski süreç kapanmak üzereyken çağrılmalıdır.
    static func cleanUp(_ urls: [URL]) {
        for url in urls { try? FileManager.default.removeItem(at: url) }
    }

    /// Kendiliğinden kurulamadığında: doğrulanmış paketi İndirilenler'e koyar ki elle taşınabilsin.
    /// İndirilenler'e yazılamazsa (izin verilmedi, yer yok) `nil` döner ve paket çalışma klasöründe KALIR;
    /// çağıran onu oradan gösterir. (Doğrulanmış paketi atıp kullanıcıyı doğrulanmamış bir indirmeye
    /// yönlendirmek, güvencenin tamamını boşa çıkarırdı.)
    static func exportForManualInstall(_ prepared: Prepared) -> URL? {
        guard let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return nil }
        let folder = downloads.appendingPathComponent("TekTik \(prepared.version)", isDirectory: true)
        let target = folder.appendingPathComponent(bundleName, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
            try FileManager.default.copyItem(at: prepared.appURL, to: target)
            try? FileManager.default.removeItem(at: prepared.workDirectory)
            return target
        } catch {
            try? FileManager.default.removeItem(at: target)
            return nil
        }
    }

    /// Yarıda kalmış bir kurulumdan (ya da komut satırından yapılıp eski kopyası silinemeyen bir
    /// güncellemeden) kalan gizli paketleri temizler. Yalnızca bu dosyanın ürettiği adlarla, bizim paket
    /// kimliğimizi taşıyan ve en az bir saatlik klasörlere dokunur.
    static func removeStaleLeftovers(beside bundle: URL) {
        let manager = FileManager.default
        let parent = bundle.deletingLastPathComponent()
        guard let names = try? manager.contentsOfDirectory(atPath: parent.path) else { return }
        let hex = Set("0123456789ABCDEFabcdef")
        for name in names {
            guard name.hasSuffix(".app") else { continue }
            var matched = false
            for prefix in [".\(appName)-eski-", ".\(appName)-yeni-"] where name.hasPrefix(prefix) {
                let middle = name.dropFirst(prefix.count).dropLast(4)
                matched = middle.count == 8 && middle.allSatisfy(hex.contains)
            }
            guard matched else { continue }
            let url = parent.appendingPathComponent(name, isDirectory: true)
            guard url.standardizedFileURL != bundle.standardizedFileURL,
                  let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]),
                  values.isDirectory == true, values.isSymbolicLink != true,
                  let modified = values.contentModificationDate, Date().timeIntervalSince(modified) > 3600,
                  let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist")) as? [String: Any],
                  info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier else { continue }
            try? manager.removeItem(at: url)
        }
    }

    static func discard(_ prepared: Prepared) {
        try? FileManager.default.removeItem(at: prepared.workDirectory)
    }

    /// Bu süreç kapandıktan sonra yerindeki (yeni) uygulamayı açacak küçük bir bekçi başlatır.
    /// Çağıran, hemen ardından uygulamayı sonlandırmalıdır.
    @discardableResult
    static func scheduleRelaunch(of app: URL) -> Bool {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Eski süreç gerçekten kapanana kadar bekle (en çok 20 sn): yoksa yeni kopya "zaten çalışıyor" deyip çıkar.
        // Değerler betiğe gömülmez, konum parametresi olarak verilir. "-n": sistem eski kopyayı bir an daha
        // "çalışıyor" sansa bile yenisi açılsın.
        let script = "i=0; while kill -0 \"$0\" 2>/dev/null && [ \"$i\" -lt 200 ]; do sleep 0.1; i=$((i+1)); done; sleep 0.3; exec /usr/bin/open -n \"$1\""
        task.arguments = ["-c", script, String(getpid()), app.path]
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return false }
        return true
    }

    // MARK: Yardımcılar

    /// Yalnızca bu kullanıcının erişebildiği bir çalışma klasörü; `destination` verilmişse onunla aynı
    /// birimde (paketin tek adımda yer değiştirebilmesi için), verilmemişse geçici klasörde.
    static func makeWorkDirectory(near destination: URL?) throws -> URL {
        let manager = FileManager.default
        let base: URL
        if let destination, let replacement = try? manager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                               appropriateFor: destination, create: true) {
            base = replacement
        } else {
            base = manager.temporaryDirectory.appendingPathComponent("TekTik-guncelleme-\(UUID().uuidString)", isDirectory: true)
            do { try manager.createDirectory(at: base, withIntermediateDirectories: true) } catch { throw Failure.replace(error.localizedDescription) }
        }
        try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: base.path)
        return base
    }

    private static func sameVolume(_ a: URL, _ b: URL) -> Bool {
        var first = stat(), second = stat()
        guard stat(a.path, &first) == 0, stat(b.path, &second) == 0 else { return false }
        return first.st_dev == second.st_dev
    }

    // MARK: İndirme

    /// Tek bir dosyayı indirir. Yönlendirmeler yalnızca güvenilen adreslere izlenir; beklenen boyut aşılırsa durur.
    final class Download: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var task: URLSessionDownloadTask?
        private var cancelled = false
        /// Beklenen tam boyut; bilinmiyorsa yalnızca üst sınır uygulanır.
        private var expectedSize: Int?
        private var destination: URL?
        private var progress: (@Sendable (Double) -> Void)?
        private var failure: Failure?
        private var moved = false
        private var continuation: CheckedContinuation<Void, Error>?

        static func makeSession(delegate: URLSessionDelegate?, resourceTimeout: TimeInterval = 15 * 60) -> URLSession {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieStorage = nil
            configuration.httpShouldSetCookies = false
            configuration.urlCache = nil
            configuration.urlCredentialStorage = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.timeoutIntervalForRequest = 30
            configuration.timeoutIntervalForResource = resourceTimeout
            configuration.waitsForConnectivity = false
            // Dil başlığı sabitlenir: sistem yoksa kullanıcının dil tercihlerini ekler (gereksiz bir bilgi).
            configuration.httpAdditionalHeaders = ["User-Agent": UpdateChecker.userAgent, "Accept-Language": "en"]
            return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        }

        func fetch(_ url: URL, expectedSize: Int?, to destination: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
            let session = Self.makeSession(delegate: self)
            defer { session.finishTasksAndInvalidate() }
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    lock.lock()
                    if cancelled {
                        lock.unlock()
                        continuation.resume(throwing: Failure.cancelled)
                        return
                    }
                    self.expectedSize = expectedSize
                    self.destination = destination
                    self.progress = progress
                    self.continuation = continuation
                    let task = session.downloadTask(with: URLRequest(url: url))
                    self.task = task
                    lock.unlock()
                    task.resume()
                }
            } onCancel: {
                self.cancel()
            }
        }

        func cancel() {
            lock.lock()
            cancelled = true
            if failure == nil { failure = .cancelled }
            let running = task
            lock.unlock()
            running?.cancel()
        }

        private func fail(_ failure: Failure) {
            lock.lock()
            if self.failure == nil { self.failure = failure }
            lock.unlock()
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            if let url = request.url, ReleaseFeed.isTrustedDownloadURL(url) {
                completionHandler(request)
            } else {
                fail(.download(.untrustedRedirect))
                completionHandler(nil)
                task.cancel()
            }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            lock.lock()
            let expected = expectedSize
            let report = progress
            lock.unlock()
            if totalBytesWritten > Int64(expected ?? ReleaseFeed.maxAssetBytes) {
                fail(.sizeMismatch)
                downloadTask.cancel()
                return
            }
            let total = expected.map(Int64.init) ?? totalBytesExpectedToWrite
            report?(total > 0 ? min(1, Double(totalBytesWritten) / Double(total)) : 0)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            guard let http = downloadTask.response as? HTTPURLResponse, http.statusCode == 200,
                  let final = http.url, ReleaseFeed.isTrustedDownloadURL(final) else {
                let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
                fail(.download(.status(code)))
                return
            }
            lock.lock()
            let target = destination
            lock.unlock()
            guard let target else { return }
            do {
                try FileManager.default.moveItem(at: location, to: target)
                lock.lock()
                moved = true
                lock.unlock()
            } catch {
                fail(.download(.system(error.localizedDescription)))
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            lock.lock()
            let pending = continuation
            continuation = nil
            let recorded = failure
            let done = moved
            self.task = nil
            lock.unlock()
            guard let pending else { return }
            if let recorded {
                pending.resume(throwing: recorded)
            } else if let error {
                pending.resume(throwing: Failure.download(.system(error.localizedDescription)))
            } else if done {
                pending.resume()
            } else {
                pending.resume(throwing: Failure.download(.incomplete))
            }
        }
    }
}
