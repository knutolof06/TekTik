import AppKit
import Combine
import TekTikCore

/// Güncelleme akışının durumu: ne zaman denetlenir, ne bulundu, kurulum hangi aşamada.
@MainActor
final class UpdateController: ObservableObject {
    /// Durumlar metin taşımaz; ne olduğunu taşır. Metinler gösterilirken, o anki dilde üretilir.
    enum Phase: Equatable {
        /// Henüz denetlenmedi.
        case idle
        case checking
        case upToDate
        case available(ReleaseInfo)
        case downloading(ReleaseInfo, fraction: Double)
        /// İndirildi; doğrulanıp yerine konuyor.
        case installing(ReleaseInfo)
        case restarting(ReleaseInfo)
        /// Doğrulandı ama yerine konamadı (ya da bu kopya kendini güncelleyemiyor). `exported`: elle
        /// taşınmak üzere dışarı verilen DOĞRULANMIŞ paket; `nil` ise doğrulama yapılamadı.
        case manual(ReleaseInfo, exported: URL?, reason: ManualReason)
        /// Yeni sürüm yerinde ama uygulama kendini yeniden başlatamadı.
        case needsRestart(ReleaseInfo)
        /// Yer değiştirme yarıda kaldı ve geri alınamadı: eski (sağlam) paket verilen adreste.
        case stranded(ReleaseInfo, URL)
        case checkFailed(UpdateChecker.Failure)
        case installFailed(ReleaseInfo, UpdateInstaller.Failure)
    }

    enum ManualReason: Equatable {
        case location(UpdateInstaller.LocationProblem)
        /// macOS paketin yerine yenisini koymaya izin vermedi (ayrıntı: sistemin hata metni).
        case replaceDenied(String)
    }

    /// Bulunan sürüm için bu kopyanın yapabileceği.
    enum InstallMode {
        /// İndir, doğrula, yerine koy, yeniden başlat.
        case selfInstall
        /// İndir ve doğrula; yerine koyamadığı için doğrulanmış paketi İndirilenler'e bırak.
        case verifiedDownload
        /// Doğrulama yapılamaz (kalıcı imza yok) ya da sürümde paket yok: yalnızca sayfayı aç.
        case pageOnly
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var lastChecked: Date?
    /// Az önce güncellendiysek, hangi sürümden geldiğimiz (bir kez gösterilir).
    @Published private(set) var updatedFrom: String?
    /// "Bu sürümü atla" denen sürüm (varsa).
    @Published private(set) var skippedVersion: AppVersion?
    /// Elle yapılan son denetim başarısız olduysa nedeni. (Bulunmuş bir sürüm ekrandayken denetim hatası
    /// onu silmez; hata bu alanla, eldeki bilginin yanında gösterilir.)
    @Published private(set) var lastCheckFailure: UpdateChecker.Failure?

    let repository: String?
    let currentVersion: AppVersion?
    /// Kendiliğinden kurulumu engelleyen durum (yoksa `nil`). Açılışta bir kez hesaplanır.
    @Published private(set) var selfInstallProblem: UpdateInstaller.LocationProblem?

    /// Kendiliğinden denetim açık mı? (Ayarlardan okunur.)
    var isAutomatic: () -> Bool = { true }
    /// Yeni sürüm bulunduğunda (ve kullanıcıya haber verilmesi gerektiğinde) çağrılır.
    var onAnnounce: ((ReleaseInfo) -> Void)?
    /// Kurulumdan hemen önce (istatistikleri kaydetmek vb. için) çağrılır.
    var willRelaunch: (() -> Void)?
    /// Kurulum, kullanıcının bilmesi gereken bir sonuçla bittiğinde (hata, elle kurulum, yeniden başlatılamadı)
    /// çağrılır: bildirim penceresi kapalıysa yeniden gösterilsin diye.
    var onOutcome: (() -> Void)?

    private let defaults: UserDefaults
    private var timer: Timer?
    private var checkTask: Task<Void, Never>?
    private var installTask: Task<Void, Never>?
    /// Süren bir denetim var mı? (Sessiz denetim ekrandaki durumu değiştirmediği için ayrıca izlenir.)
    private var checkInFlight = false
    private var download: UpdateInstaller.Download?
    /// Kurulumdan kalan, süreç kapanırken silinecek kalıntılar (eski paket, çalışma klasörü).
    private var exitCleanup: [URL] = []
    /// Yerine konan yeni paketin adresi (yeniden başlatma için).
    private var installedDestination: URL?
    /// En son hangi sürüm, ne zaman duyuruldu? (Aynı sürüm günde bir kereden sık hatırlatılmaz.)
    private var lastAnnounced: (version: AppVersion, at: Date)?

    private enum Key {
        static let lastSuccess = "update.lastSuccess"
        static let lastAttempt = "update.lastAttempt"
        static let skipped = "update.skippedVersion"
        static let postponedUntil = "update.postponedUntil"
        static let pendingFrom = "update.pendingFromVersion"
        static let pendingTo = "update.pendingToVersion"
        static let incompatible = "update.incompatibleVersion"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        repository = UpdateChecker.repository
        currentVersion = UpdateChecker.currentVersion
        lastChecked = defaults.object(forKey: Key.lastSuccess) as? Date
        skippedVersion = defaults.string(forKey: Key.skipped).flatMap(AppVersion.init)
    }

    /// Bu derlemede güncelleme denetimi yapılabiliyor mu?
    var isConfigured: Bool { repository != nil && currentVersion != nil }

    /// Kurulmayı bekleyen sürüm. (Kurulmuş ama yeniden başlatılamamış ya da yarıda kalmış durumlar
    /// "kurulabilir" değildir.)
    var availableRelease: ReleaseInfo? {
        switch phase {
        case .available(let release), .downloading(let release, _), .installing(let release), .restarting(let release),
             .manual(let release, _, _), .installFailed(let release, _):
            return release
        case .idle, .checking, .upToDate, .checkFailed, .needsRestart, .stranded:
            return nil
        }
    }

    /// İndirme ya da kurulum sürüyor mu? (Bu sırada denetim sonuçları ekrandaki durumu değiştirmez.)
    private var isInstalling: Bool {
        switch phase {
        case .downloading, .installing, .restarting: return true
        default: return false
        }
    }

    /// Bu oturumda artık denetim ya da kurulum yapılmayacak durumlar: paket zaten değişti (ya da yerinde
    /// değil); çalışan süreç eski sürüm olduğu için yeni bir denetim aynı sürümü "yeni" sanardı.
    private var isSettled: Bool {
        switch phase {
        case .needsRestart, .stranded: return true
        default: return false
        }
    }

    var isBusy: Bool {
        switch phase {
        case .checking, .downloading, .installing, .restarting: return true
        default: return false
        }
    }

    func installMode(for release: ReleaseInfo) -> InstallMode {
        guard release.asset != nil else { return .pageOnly }
        guard let problem = selfInstallProblem else { return .selfInstall }
        return problem.canStillVerify ? .verifiedDownload : .pageOnly
    }

    /// Gösterilen sürümün sayfası (adres yanıttan alınmaz; depo adı ve etiketten kurulur).
    var releasesPage: URL? {
        availableRelease?.pageURL ?? repository.flatMap(ReleaseFeed.releasesPageURL(repository:))
    }

    // MARK: Yaşam döngüsü

    func start() {
        noteFinishedUpdate()
        guard isConfigured else { return }
        Task.detached(priority: .utility) { [weak self] in
            var problem: UpdateInstaller.LocationProblem?
            switch UpdateInstaller.installLocation() {
            case .success(let bundle): UpdateInstaller.removeStaleLeftovers(beside: bundle)
            case .failure(let found): problem = found
            }
            // Kimlik sorunu yer sorunundan önce gelir: kimlik yoksa hiçbir paket doğrulanamaz.
            if case .failure(let found) = UpdateInstaller.identity() { problem = found }
            let result = problem
            await self?.setSelfInstallProblem(result)
        }
        // Açılıştan kısa süre sonra, ardından yarım saatte bir "sırası geldi mi?" diye bak.
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.checkIfDue() }
        let timer = Timer(timeInterval: 30 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkIfDue() }
        }
        timer.tolerance = 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func setSelfInstallProblem(_ problem: UpdateInstaller.LocationProblem?) {
        selfInstallProblem = problem
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Uygulama kapanırken, en son adım olarak çağrılır: kurulumdan kalan eski paketi siler. Daha önce
    /// silinmez, çünkü çalışan süreç hâlâ o pakettir.
    func performExitCleanup() {
        guard !exitCleanup.isEmpty else { return }
        UpdateInstaller.cleanUp(exitCleanup)
        exitCleanup = []
    }

    /// Bir önceki çalıştırmada başlatılan kurulum bu sürümle sonuçlandıysa bunu bir kez bildir.
    private func noteFinishedUpdate() {
        guard let target = defaults.string(forKey: Key.pendingTo) else { return }
        let from = defaults.string(forKey: Key.pendingFrom)
        defaults.removeObject(forKey: Key.pendingTo)
        defaults.removeObject(forKey: Key.pendingFrom)
        if let current = currentVersion, AppVersion(target) == current, let from, AppVersion(from) != current {
            updatedFrom = from
        }
    }

    func acknowledgeUpdated() {
        updatedFrom = nil
    }

    /// Görsel doğrulama anlık görüntüleri için (yalnızca --render-snapshots kipinde çağrılır).
    func loadDemo(_ phase: Phase, problem: UpdateInstaller.LocationProblem? = nil) {
        self.phase = phase
        selfInstallProblem = problem
    }

    // MARK: Denetim

    /// Yarım saatte bir çağrılır: ertelenmiş bir bildirimin zamanı geldiyse hatırlatır, denetimin sırası
    /// geldiyse GitHub'a sorar.
    func checkIfDue() {
        guard isConfigured, isAutomatic(), !isBusy, !isSettled else { return }
        // Hatırlatma ağ denetimine bağlı değildir: bulunan sürüm ekranda bekliyorsa ve "Daha Sonra"
        // süresi dolduysa yeniden sor.
        // (Kurulum hatası ya da elle kurulum ekranında kalmış bir sürüm de hatırlatılır.)
        if let release = availableRelease { announce(release, force: false) }
        guard !checkInFlight,
              UpdateSchedule.isCheckDue(now: Date(), lastSuccess: defaults.object(forKey: Key.lastSuccess) as? Date,
                                        lastAttempt: defaults.object(forKey: Key.lastAttempt) as? Date) else { return }
        check(userInitiated: false)
    }

    /// Ayarlardaki "Şimdi Denetle" / "Yeniden Denetle".
    func checkNow() {
        check(userInitiated: true)
    }

    private func check(userInitiated: Bool) {
        guard let repository, let current = currentVersion, !isInstalling, !isSettled else { return }
        // Elle denetim, süren sessiz bir denetimin yerini alır; iki elle denetim üst üste binmez.
        if phase == .checking { return }
        checkTask?.cancel()
        // Kendiliğinden denetim, ekranda duran bir sonucu (bulunan sürüm, hata) sessizce silmesin.
        let previous = phase
        let known = availableRelease
        if userInitiated { lastCheckFailure = nil }
        if userInitiated || previous == .idle || previous == .upToDate { phase = .checking }
        checkInFlight = true
        defaults.set(Date(), forKey: Key.lastAttempt)

        checkTask = Task { [weak self] in
            let outcome: Result<UpdateChecker.Result, Error>
            do { outcome = .success(try await UpdateChecker.fetchLatest(repository: repository)) } catch { outcome = .failure(error) }
            guard let self, !Task.isCancelled else { return }
            self.checkInFlight = false
            // Bu arada kullanıcı kurulumu başlattıysa denetim sonucu ekrandaki durumu ezmesin.
            guard !self.isInstalling, !self.isSettled else {
                if case .success = outcome { self.defaults.set(Date(), forKey: Key.lastSuccess) }
                return
            }
            switch outcome {
            case .success(let result):
                let now = Date()
                self.defaults.set(now, forKey: Key.lastSuccess)
                self.lastChecked = now
                self.lastCheckFailure = nil
                guard let release = result.release, release.version > current else {
                    self.phase = .upToDate
                    return
                }
                // Atlanan sürüm artık en son sürüm değilse (yenisi çıktı ya da o sürüm geri çekildi) kaydı sil.
                if let skipped = self.skippedVersion, skipped != release.version { self.setSkipped(nil) }
                self.adopt(release, userInitiated: userInitiated)
                // "Atla" denmiş sürüm, kullanıcı elle denetlese de bildirim penceresiyle sorulmaz (Ayarlar'da görünür).
                self.announce(release, force: userInitiated && release.version != self.skippedVersion)
            case .failure(let error):
                // Kendiliğinden denetimdeki hata gürültü yapmaz; önceki durum korunur, bir saat sonra yeniden denenir.
                if userInitiated {
                    let failure = error as? UpdateChecker.Failure ?? .network(error.localizedDescription)
                    if known != nil {
                        // Bulunmuş bir sürüm vardı: ağ hatası onu (ve kurma olanağını) silmesin.
                        self.phase = previous
                        self.lastCheckFailure = failure
                    } else {
                        self.phase = .checkFailed(failure)
                    }
                } else if self.phase == .checking {
                    self.phase = previous
                }
            }
        }
    }

    /// Denetimin bulduğu sürümü ekrandaki duruma işler.
    private func adopt(_ release: ReleaseInfo, userInitiated: Bool) {
        // Sürüm NUMARASI ile karşılaştır: aynı sürüm bir kez API'den (notlar, boyut, özet ile), bir kez
        // yedek yoldan (bunlar olmadan) gelebilir; kayıtların eşit olmaması "yeni sürüm" demek değildir.
        guard !userInitiated, phase != .checking, availableRelease?.version == release.version else {
            phase = .available(release)
            return
        }
        // Aynı sürüm için ekranda zaten bir sonuç var (kurulum hatası, elle kurulum): onu koru.
        // Yalnızca düz "bulundu" durumunda kaydı tazele; ama zengin kaydı yoksul olanla değiştirme.
        if case .available(let known) = phase, release != known {
            let losesDetail = known.asset?.size != nil && release.asset?.size == nil
            if !losesDetail { phase = .available(release) }
        }
    }

    /// Kullanıcıya "yeni sürüm var" diye haber verir. `force`: kullanıcı kendisi sorduysa süzgeçler uygulanmaz.
    private func announce(_ release: ReleaseInfo, force: Bool) {
        guard let current = currentVersion else { return }
        let now = Date()
        if !force {
            guard UpdateSchedule.shouldAnnounce(latest: release.version, current: current, skipped: skippedVersion,
                                                postponedUntil: defaults.object(forKey: Key.postponedUntil) as? Date,
                                                now: now) else { return }
            // Bu Mac'te kurulamayacağı anlaşılan sürüm her gün yeniden sorulmaz.
            guard !isKnownIncompatible(release.version) else { return }
            if let last = lastAnnounced, last.version == release.version, now >= last.at,
               now.timeIntervalSince(last.at) < UpdateSchedule.remindInterval { return }
        }
        lastAnnounced = (release.version, now)
        onAnnounce?(release)
    }

    // MARK: Kullanıcı kararları

    /// "Daha sonra": bir gün sonra yeniden hatırlat.
    func postpone() {
        defaults.set(Date().addingTimeInterval(UpdateSchedule.remindInterval), forKey: Key.postponedUntil)
    }

    /// "Bu sürümü atla": bu sürüm için bir daha sorma (yenisi çıkınca sorulur).
    func skip() {
        guard let release = availableRelease, !isBusy else { return }
        setSkipped(release.version)
    }

    func undoSkip() {
        setSkipped(nil)
    }

    private func setSkipped(_ version: AppVersion?) {
        if let version {
            defaults.set(version.description, forKey: Key.skipped)
        } else {
            defaults.removeObject(forKey: Key.skipped)
        }
        skippedVersion = version
    }

    func openReleasePage() {
        if let url = releasesPage { NSWorkspace.shared.open(url) }
    }

    /// Elle kurulacak (ya da yarıda kalan kurulumdan kalan) paketi Finder'da gösterir.
    func revealExported() {
        switch phase {
        case .manual(_, let exported?, _):
            // Kullanıcı paketi bu arada taşımış ya da silmiş olabilir: olmayan bir dosyayı gösterme.
            if FileManager.default.fileExists(atPath: exported.path) {
                NSWorkspace.shared.activateFileViewerSelecting([exported])
            } else {
                resetToAvailable()
            }
        case .stranded(_, let old): NSWorkspace.shared.activateFileViewerSelecting([old])
        default: break
        }
    }

    /// Dışarı verilen paket İndirilenler klasöründe mi? (Değilse geçici klasördedir; metin buna göre seçilir.)
    static func isInDownloads(_ url: URL) -> Bool {
        guard let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return false }
        return url.standardizedFileURL.path.hasPrefix(downloads.standardizedFileURL.path + "/")
    }

    /// Kurulum hatasından ya da elle kurulum ekranından "bulundu" durumuna döner.
    func resetToAvailable() {
        if let release = availableRelease, !isBusy { phase = .available(release) }
    }

    // MARK: Kurulum

    /// Kurulum hatasından sonra "Yeniden Dene". Hata sürüm kaydının bayatladığını düşündürüyorsa (boyut ya
    /// da özet tutmadı, dosya bulunamadı) önce GitHub'a yeniden sorulur.
    func retryInstall() {
        guard case .installFailed(let release, let failure) = phase else { return }
        phase = .available(release)
        install(refreshingRelease: failure.suggestsStaleRelease)
    }

    /// Bulunan sürümü indirir, doğrular, kurar ve uygulamayı yeniden başlatır. Bu kopya yerine koyamıyorsa
    /// (yeri uygun değil) doğrulanmış paketi İndirilenler'e bırakır.
    func install(refreshingRelease: Bool = false) {
        guard let known = availableRelease, let current = currentVersion, let repository, !isBusy, !isSettled else { return }
        guard known.asset != nil else {
            openReleasePage()
            return
        }
        if let problem = selfInstallProblem, !problem.canStillVerify {
            // Bu kopyanın kalıcı bir imza kimliği yok: hiçbir paketi doğrulayamaz. Sürüm sayfasını göster.
            phase = .manual(known, exported: nil, reason: .location(problem))
            openReleasePage()
            return
        }

        let download = UpdateInstaller.Download()
        self.download = download
        phase = .downloading(known, fraction: 0)
        installTask = Task { [weak self] in
            var release = known
            if refreshingRelease, let result = try? await UpdateChecker.fetchLatest(repository: repository) {
                guard let self else { return }
                guard !Task.isCancelled else {
                    self.download = nil
                    self.phase = .available(known)
                    return
                }
                guard let fresh = result.release, fresh.version > current else {
                    // Sürüm geri çekilmiş.
                    self.download = nil
                    self.phase = .upToDate
                    return
                }
                guard fresh.version == known.version, fresh.asset != nil else {
                    // Bu arada başka bir sürüm çıkmış (ya da paket kaldırılmış): sormadan onu kurma.
                    self.download = nil
                    self.phase = .available(fresh)
                    return
                }
                release = fresh
                self.phase = .downloading(release, fraction: 0)
            }
            guard let asset = release.asset else {
                self?.download = nil
                self?.phase = .available(release)
                return
            }
            do {
                let shown = release
                let prepared = try await UpdateInstaller.prepare(release: release, asset: asset, current: current, download: download, progress: { fraction in
                    Task { @MainActor in
                        guard let self, case .downloading(let active, let previous) = self.phase, active == shown,
                              fraction - previous >= 0.01 || fraction >= 1 else { return }
                        self.phase = .downloading(shown, fraction: fraction)
                    }
                }, verifying: {
                    // İndirme bitti; doğrulama sürerken "indiriliyor %100 / Vazgeç" görünmesin.
                    Task { @MainActor in
                        guard let self, case .downloading(let active, _) = self.phase, active == shown else { return }
                        self.phase = .installing(shown)
                    }
                })
                guard let self else { return UpdateInstaller.discard(prepared) }
                guard !Task.isCancelled else {
                    UpdateInstaller.discard(prepared)
                    self.download = nil
                    self.phase = .available(release)
                    return
                }
                self.phase = .installing(release)
                await self.finishInstall(prepared, release: release, from: current)
            } catch {
                guard let self else { return }
                self.download = nil
                let failure = error as? UpdateInstaller.Failure ?? .replace(error.localizedDescription)
                switch failure {
                case .cancelled:
                    self.phase = .available(release)
                case .notInstallable(let problem):
                    self.selfInstallProblem = problem
                    self.settle(.manual(release, exported: nil, reason: .location(problem)))
                default:
                    if failure.isIncompatibility { self.noteIncompatible(release.version) }
                    self.settle(.installFailed(release, failure))
                }
            }
        }
    }

    /// Kurulumun dosya işinin sonucu (ana iş parçacığının dışında üretilir).
    private enum InstallOutcome: Sendable {
        case installed(UpdateInstaller.Installed)
        /// Doğrulandı ama yerine konamadı: doğrulanmış paket elle taşınmak üzere dışarıda.
        case manual(exported: URL, reason: ManualReason)
        case stranded(URL)
        case failed(UpdateInstaller.Failure)
    }

    private func finishInstall(_ prepared: UpdateInstaller.Prepared, release: ReleaseInfo, from current: AppVersion) async {
        download = nil
        // Yerine koyma (ve gerekirse İndirilenler'e kopyalama) dosya işidir; arayüzü bekletmesin.
        let outcome = await Task.detached(priority: .userInitiated) { () -> InstallOutcome in
            // İndirilenler'e konamazsa doğrulanmış paket çalışma klasöründe kalır ve oradan gösterilir.
            // (Atıp kullanıcıyı doğrulanmamış bir indirmeye yönlendirmek güvenceyi boşa çıkarırdı.)
            func handOver(_ reason: ManualReason) -> InstallOutcome {
                .manual(exported: UpdateInstaller.exportForManualInstall(prepared) ?? prepared.appURL, reason: reason)
            }
            if case .failure(let problem) = UpdateInstaller.installLocation() {
                // Paket doğrulandı ama bu kopya yerine koyamıyor.
                return handOver(.location(problem))
            }
            do {
                return .installed(try UpdateInstaller.install(prepared))
            } catch UpdateInstaller.Failure.replace(let detail) {
                // Doğrulandı ama yerine konamadı (izin, sistem koruması…).
                return handOver(.replaceDenied(detail))
            } catch UpdateInstaller.Failure.notInstallable(let problem) {
                return handOver(.location(problem))
            } catch UpdateInstaller.Failure.stranded(let old) {
                return .stranded(old)
            } catch {
                UpdateInstaller.discard(prepared)
                return .failed(error as? UpdateInstaller.Failure ?? .replace(error.localizedDescription))
            }
        }.value

        let installed: UpdateInstaller.Installed
        switch outcome {
        case .installed(let value):
            installed = value
        case .manual(let exported, let reason):
            settle(.manual(release, exported: exported, reason: reason))
            NSWorkspace.shared.activateFileViewerSelecting([exported])
            return
        case .stranded(let old):
            // Çok nadir: yer değiştirme yarıda kaldı ve geri alınamadı. Eski paket silinmedi; yerini göster.
            settle(.stranded(release, old))
            NSWorkspace.shared.activateFileViewerSelecting([old])
            return
        case .failed(let failure):
            settle(.installFailed(release, failure))
            return
        }
        exitCleanup.append(contentsOf: installed.cleanup)
        installedDestination = installed.destination
        phase = .restarting(release)
        defaults.set(current.description, forKey: Key.pendingFrom)
        defaults.set(prepared.version.description, forKey: Key.pendingTo)
        defaults.removeObject(forKey: Key.postponedUntil)
        defaults.removeObject(forKey: Key.incompatible)
        setSkipped(nil)
        willRelaunch?()
        defaults.synchronize()
        if UpdateInstaller.scheduleRelaunch(of: installed.destination) {
            // Bildirim penceresi "yeniden başlatılıyor" yazısını bir an göstersin.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { NSApp.terminate(nil) }
        } else {
            settle(.needsRestart(release))
        }
    }

    /// Kurulumun kullanıcıya gösterilmesi gereken bir sonucunu işler.
    private func settle(_ outcome: Phase) {
        phase = outcome
        onOutcome?()
    }

    // MARK: Bu Mac'te kurulamayan sürüm

    /// Sürüm + sistem + işlemci: sistem güncellenirse (ya da uygulama başka kipte çalışırsa) kayıt geçersizleşir.
    private func incompatibilityMark(_ version: AppVersion) -> String {
        #if arch(arm64)
        let processor = "arm64"
        #else
        let processor = "x86_64"
        #endif
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version)@\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)/\(processor)"
    }

    private func noteIncompatible(_ version: AppVersion) {
        defaults.set(incompatibilityMark(version), forKey: Key.incompatible)
    }

    private func isKnownIncompatible(_ version: AppVersion) -> Bool {
        defaults.string(forKey: Key.incompatible) == incompatibilityMark(version)
    }

    /// "Yeni sürüm yerinde ama yeniden başlatılamadı" durumunda: uygulamadan çıkar (bir kez daha yeniden
    /// başlatmayı dener; olmazsa kullanıcı uygulamayı kendisi açar).
    func quitToFinishUpdate() {
        guard case .needsRestart = phase else { return }
        if let destination = installedDestination { UpdateInstaller.scheduleRelaunch(of: destination) }
        NSApp.terminate(nil)
    }

    func cancelDownload() {
        guard case .downloading = phase else { return }
        download?.cancel()
        installTask?.cancel()
    }

    // MARK: Metinler (gösterilirken, o anki dilde üretilir)

    static func describe(_ problem: UpdateInstaller.LocationProblem) -> String {
        switch problem {
        case .notABundle:
            return T("Bu kopya bir uygulama paketi olarak çalışmıyor; kendini güncelleyemez.",
                     "This copy is not running as an app bundle, so it cannot update itself.")
        case .translocated:
            return T("TekTık indirildiği yerden çalışıyor ve kendini yerinde güncelleyemiyor. Yeni sürüm indirilip doğrulanır ve İndirilenler klasörüne konur; oradan Uygulamalar klasörüne taşı. Uygulamalar’daki kopya sonraki güncellemeleri kendisi kurar.",
                     "TekTık is running from where it was downloaded and cannot update itself in place. The new version is downloaded, verified and put in your Downloads folder; move it to Applications from there. A copy in Applications installs later updates by itself.")
        case .notWritable:
            return T("TekTık’ın bulunduğu klasöre yazılamıyor. Yeni sürüm indirilip doğrulanır ve İndirilenler klasörüne konur; yerine sen taşırsın.",
                     "The folder containing TekTık is not writable. The new version is downloaded, verified and put in your Downloads folder for you to move into place.")
        case .unsignedBuild:
            return T("Bu kopya kalıcı bir kimlikle imzalanmamış; güncellemenin aynı kaynaktan geldiği doğrulanamaz. Yeni sürümü elle kur.",
                     "This copy is not signed with a stable identity, so an update cannot be verified as coming from the same source. Install the new version by hand.")
        case .sourceBuild:
            return T("Bu kopya kaynaktan derlenmiş ve yayımlanan sürümlerden farklı bir imza taşıyor; yayımlanan paketler onunla doğrulanamaz. Güncellemek için kaynağı güncelleyip yeniden derle (git pull, ardından Scripts/build-app.sh --install).",
                     "This copy was built from source and carries a different signature from the published releases, so published packages cannot be verified against it. To update, pull the source and build again (git pull, then Scripts/build-app.sh --install).")
        }
    }

    /// `exported`: doğrulanmış paket zaten dışarı verildi mi? (Öyleyse "indirilip konur" anlatımı gereksizdir.)
    static func describe(_ reason: ManualReason, exported: Bool = false) -> String {
        switch reason {
        case .location(.translocated) where exported:
            return T("TekTık indirildiği yerden çalışıyor ve kendini yerinde güncelleyemiyor.",
                     "TekTık is running from where it was downloaded and cannot update itself in place.")
        case .location(.notWritable) where exported:
            return T("TekTık’ın bulunduğu klasöre yazılamıyor.", "The folder containing TekTık is not writable.")
        case .location(let problem):
            return describe(problem)
        case .replaceDenied(let detail):
            return T("macOS, uygulamanın yerine yenisini koymaya izin vermedi (\(detail)).",
                     "macOS did not allow replacing the app (\(detail)).")
        }
    }

    static func describe(_ failure: UpdateChecker.Failure) -> String {
        switch failure {
        case .notConfigured:
            return T("Bu derlemede güncelleme kaynağı tanımlı değil.", "No update source is configured in this build.")
        case .network(let detail):
            return T("GitHub’a ulaşılamadı: \(detail)", "Could not reach GitHub: \(detail)")
        case .rateLimited:
            return T("GitHub şu an çok fazla istek aldığını söylüyor. Bir saat sonra yeniden dene.",
                     "GitHub says it is receiving too many requests. Try again in an hour.")
        case .server(let code):
            return T("GitHub beklenmeyen bir yanıt verdi (\(code)).", "GitHub returned an unexpected response (\(code)).")
        case .unreadable(let reason):
            let detail: String
            switch reason {
            case .noReply: detail = T("yanıt yok", "no reply")
            case .tooLarge: detail = T("yanıt çok büyük", "the reply is too large")
            case .unexpected: detail = T("beklenmeyen yanıt", "unexpected reply")
            case .unknownTag(let tag): detail = T("tanınmayan sürüm etiketi: \(tag)", "unrecognised version tag: \(tag)")
            }
            return T("Sürüm bilgisi okunamadı (\(detail)).", "The release information could not be read (\(detail)).")
        }
    }

    static func describe(_ failure: UpdateInstaller.Failure) -> String {
        switch failure {
        case .download(let problem):
            let detail: String
            switch problem {
            case .badAddress: detail = T("geçersiz paket adresi", "invalid package address")
            case .untrustedRedirect: detail = T("güvenilmeyen bir adrese yönlendirildi", "redirected to an untrusted address")
            case .status(let code): detail = T("sunucu yanıtı \(code)", "server replied \(code)")
            case .incomplete: detail = T("indirme tamamlanamadı", "the download did not complete")
            case .noAsset: detail = T("sürümde kurulabilir paket yok", "the release has no installable package")
            case .system(let text): detail = text
            }
            return T("İndirilemedi: \(detail)", "Download failed: \(detail)")
        case .sizeMismatch:
            return T("İndirilen dosyanın boyutu GitHub’ın bildirdiğiyle uyuşmuyor. Kurulmadı.",
                     "The downloaded file’s size does not match what GitHub reported. Nothing was installed.")
        case .digestMismatch:
            return T("İndirilen dosya bozuk (özet tutmuyor). Kurulmadı.",
                     "The downloaded file is damaged (checksum mismatch). Nothing was installed.")
        case .archive(let problem):
            let detail: String
            switch problem {
            case .none: detail = T("dosya okunamadı", "the file could not be read")
            case .notAZip: detail = T("zip dosyası değil", "not a zip file")
            case .unsupported: detail = T("desteklenmeyen arşiv türü", "unsupported kind of archive")
            case .unsafeEntry: detail = T("içinde güvenli olmayan bir kayıt var", "it contains an unsafe entry")
            case .tooLarge: detail = T("çok büyük", "too large")
            case .corrupt: detail = T("bozuk", "damaged")
            }
            return T("Güncelleme paketi beklenen biçimde değil (\(detail)). Kurulmadı.",
                     "The update package is not in the expected form (\(detail)). Nothing was installed.")
        case .signature(let problem):
            let detail: String
            switch problem {
            case .unreadable(let status):
                detail = T("imza okunamadı, kod \(status)", "signature unreadable, code \(status)")
            case .invalid(let status, _):
                switch status {
                case errSecCSReqFailed: detail = T("farklı bir kimlikle imzalanmış", "signed with a different identity")
                case errSecCSUnsigned: detail = T("imzasız", "unsigned")
                default: detail = T("içerik imzalandıktan sonra değiştirilmiş, kod \(status)", "contents changed after signing, code \(status)")
                }
            }
            return T("Paketin imzası bu TekTık’ın imzasıyla aynı kaynaktan değil ya da bozuk (\(detail)). Güvenlik nedeniyle kurulmadı.",
                     "The package’s signature is damaged or not from the same source as this TekTık (\(detail)). It was not installed, for safety.")
        case .unexpectedContent(let path):
            // Ad paketten gelir (güvenilmeyen veri): yalnızca son bileşeni, zararsız karakterlerle ve kısaltarak göster.
            let last = path.split(separator: "/").last.map(String.init) ?? ""
            let safe = String(last.unicodeScalars.map { scalar -> Character in
                let allowed = scalar.isASCII && (scalar.properties.isAlphabetic || ("0"..."9").contains(Character(scalar)) || "._- ".unicodeScalars.contains(scalar))
                return allowed ? Character(scalar) : "?"
            }.prefix(40))
            return T("Pakette beklenmeyen ya da imzanın kapsamadığı bir öğe var (\(safe)). Güvenlik nedeniyle kurulmadı.",
                     "The package contains an item that is unexpected or not covered by its signature (\(safe)). It was not installed, for safety.")
        case .wrongApp:
            return T("Paketin içinden TekTık çıkmadı. Kurulmadı.", "The package does not contain TekTık. Nothing was installed.")
        case .wrongArchitecture:
            return T("Yeni sürüm bu Mac’in işlemcisinde çalışmıyor. Kurulmadı; eski sürüm yerinde.",
                     "The new version does not run on this Mac’s processor. Nothing was installed; the old version is still in place.")
        case .versionMismatch(let found):
            return T("Paketin içindeki sürüm (\(found)) duyurulan sürümle aynı değil. Kurulmadı.",
                     "The version inside the package (\(found)) is not the announced one. Nothing was installed.")
        case .notNewer(let found):
            return T("Paketin içindeki sürüm (\(found)) kurulu olandan yeni değil. Kurulmadı.",
                     "The version inside the package (\(found)) is not newer than the installed one. Nothing was installed.")
        case .needsNewerSystem(let minimum):
            return T("Yeni sürüm en az macOS \(minimum) gerektiriyor.", "The new version requires macOS \(minimum) or later.")
        case .replace(let detail):
            return T("Yeni sürüm yerine konamadı (\(detail)).", "The new version could not be put in place (\(detail)).")
        case .stranded(let old):
            return T("Güncelleme yarıda kaldı; çalışan kopya şurada: \(old.path)", "The update was interrupted; the working copy is at \(old.path)")
        case .notInstallable(let problem):
            return describe(problem)
        case .cancelled:
            return T("Vazgeçildi.", "Cancelled.")
        }
    }

    /// Paketin kendisine güvenilemediğinde, hata metninin altında gösterilen uyarı.
    static var trustWarning: String {
        T("Bu paketi elle de kurma. Geliştirici imza anahtarını değiştirdiğini duyurmadıysa, bu paket TekTık’ın yapımcısından gelmiyor olabilir.",
          "Do not install this package by hand either. Unless the developer has announced a change of signing key, it may not come from TekTık’s maker.")
    }
}
