import AppKit
import SwiftUI
import TekTikCore

/// Arayüz açmadan çalışan yardımcı kipler:
///   TekTik --self-check            ortam ve izin durumunu JSON olarak yazar
///   TekTik --render-snapshots DIR  ayar bölmelerini PNG olarak DIR içine çizer (görsel doğrulama için)
///   TekTik --check-update          GitHub'daki en son sürümü sorar, sonucu JSON olarak yazar
///   TekTik --verify-update ZIP     bir güncelleme paketinin bu TekTık tarafından kabul edilip edilmeyeceğini sınar
///   TekTik --update-now            yeni sürüm varsa indirir, doğrular ve bu paketin yerine koyar (yeniden başlatmaz)
///   TekTik --install-update ZIP    elle indirilmiş bir paketi aynı doğrulamalardan geçirip bu paketin yerine koyar
/// Son iki kip, bu paketten çalışan bir TekTık varsa onu yeniden başlatmaz; çıktıdaki "restartRequired"
/// alanı bunu bildirir (yeni sürüm, TekTık'tan çıkıp yeniden açınca devreye girer).
enum CommandLineTools {
    @MainActor
    static func runIfRequested() {
        let arguments = CommandLine.arguments
        // Değer bekleyen bir komut değersiz verildiyse, komut satırı aracı yerine uygulamanın (arayüzle)
        // açılması şaşırtıcı olurdu: hata verip çık.
        for flag in ["--verify-update", "--install-update", "--render-snapshots"] {
            if let index = arguments.firstIndex(of: flag), arguments.count <= index + 1 || arguments[index + 1].hasPrefix("--") {
                emit(["ok": false, "error": "\(flag): eksik değer (dosya ya da klasör yolu bekleniyor)"])
                exit(2)
            }
        }
        if arguments.contains("--self-check") {
            selfCheck()
            exit(0)
        }
        if arguments.contains("--check-update") {
            exit(checkUpdate())
        }
        if let index = arguments.firstIndex(of: "--verify-update"), arguments.count > index + 1 {
            let expected = arguments.firstIndex(of: "--expect-version").flatMap { arguments.count > $0 + 1 ? arguments[$0 + 1] : nil }
            exit(verifyUpdate(zip: URL(fileURLWithPath: arguments[index + 1]), expectedVersion: expected))
        }
        if arguments.contains("--update-now") {
            exit(updateNow())
        }
        if let index = arguments.firstIndex(of: "--install-update"), arguments.count > index + 1 {
            exit(installUpdate(zip: URL(fileURLWithPath: arguments[index + 1])))
        }
        if let index = arguments.firstIndex(of: "--render-snapshots"), arguments.count > index + 1 {
            let language = arguments.firstIndex(of: "--language").flatMap { arguments.count > $0 + 1 ? arguments[$0 + 1] : nil }
            renderSnapshots(to: URL(fileURLWithPath: arguments[index + 1]), language: language)
            exit(0)
        }
    }

    private static func selfCheck() {
        let trust: String
        switch Permissions.trust {
        case .full: trust = "full"
        case .limited: trust = "limited"
        case .none: trust = "none"
        }
        let mouse = CGEvent(source: nil)?.location ?? .zero
        let hit = WindowHitTest.window(at: mouse, ignoring: [])
        let frontPID = PrivateAPI.frontmostPID()

        var tapCreated = false
        if Permissions.trust == .full {
            let engine = ClickEngine(settings: Atomic(Settings()), ignoredWindows: Atomic([]), ownWindows: OwnWindows())
            tapCreated = engine.start()
            engine.stop()
        }

        let report: [String: Any] = [
            "macOS": ProcessInfo.processInfo.operatingSystemVersionString,
            "bundleID": Bundle.main.bundleIdentifier ?? "(paket değil)",
            "version": AboutPane.version,
            "trust": trust,
            "usesProtectionOverridePane": Permissions.usesProtectionOverridePane,
            "eventTapCreated": tapCreated,
            "privateSymbols": [
                "GetProcessForPID": PrivateAPI.getProcessForPID != nil,
                "GetProcessPID": PrivateAPI.getProcessPID != nil,
                "_SLPSGetFrontProcess": PrivateAPI.getFrontProcess != nil,
                "_SLPSSetFrontProcessWithOptions": PrivateAPI.setFrontProcessWithOptions != nil,
                "SLPSPostEventRecordTo": PrivateAPI.postEventRecordTo != nil,
                "_AXUIElementGetWindow": PrivateAPI.axGetWindow != nil,
                "SLSMainConnectionID": PrivateAPI.mainConnectionID != nil,
                "SLSFindWindowAndOwner": PrivateAPI.findWindowAndOwner != nil,
                "SLSConnectionGetPID": PrivateAPI.connectionGetPID != nil,
                "SLSGetWindowLevel": PrivateAPI.getWindowLevel != nil,
            ],
            "fastPathAvailable": PrivateAPI.canFocusByWindowID,
            "postEventAccess": PrivateAPI.canPostEvents(),
            "canVerifyKeyWindow": PrivateAPI.canVerifyKeyWindow,
            "frontmostPID": frontPID.map { Int($0) } ?? -1,
            "frontmostApp": frontPID.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier } ?? "?",
            "windowUnderPointer": hit.map { ["id": Int($0.id), "pid": Int($0.pid), "layer": $0.layer] as [String: Any] } ?? [:],
            "publicWindowListCount": WindowHitTest.onScreenWindows().count,
            "loginItemAvailable": LoginItem.isAvailable,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            print(text)
        }
    }

    // MARK: Güncelleme

    private static func emit(_ report: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            print(text)
        }
    }

    /// Eşzamansız bir işi, arayüz döngüsü olmadan sonuna kadar bekler (yalnızca komut satırı kipleri için).
    private static func wait<Value: Sendable>(_ body: @escaping @Sendable () async -> Value) -> Value {
        let box = Atomic<Value?>(nil)
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            box.value = await body()
            done.signal()
        }
        done.wait()
        return box.value!
    }

    private static func installability() -> (ok: Bool, problem: String, requirement: String) {
        var problem = ""
        if case .failure(let found) = UpdateInstaller.installLocation() { problem = String(describing: found) }
        var requirement = ""
        switch UpdateInstaller.identity() {
        case .success(let own): requirement = own.requirementText
        case .failure(let found): if problem.isEmpty { problem = String(describing: found) }
        }
        return (problem.isEmpty, problem, requirement)
    }

    private static func describe(_ release: ReleaseInfo) -> [String: Any] {
        var report: [String: Any] = ["version": release.version.description, "tag": release.tag, "page": release.pageURL.absoluteString]
        if let asset = release.asset {
            report["asset"] = ["name": asset.name, "size": asset.size ?? -1, "sha256": asset.sha256 ?? "", "url": asset.url.absoluteString]
        }
        return report
    }

    private static func checkUpdate() -> Int32 {
        let install = installability()
        var report: [String: Any] = [
            "repository": UpdateChecker.repository ?? "",
            "current": UpdateChecker.currentVersion?.description ?? "",
            "canSelfInstall": install.ok,
            "selfInstallProblem": install.problem,
            "signatureRequirement": install.requirement,
        ]
        guard let repository = UpdateChecker.repository, let current = UpdateChecker.currentVersion else {
            report["error"] = "güncelleme kaynağı tanımlı değil"
            emit(report)
            return 1
        }
        let outcome: Result<UpdateChecker.Result, Error> = wait {
            do { return .success(try await UpdateChecker.fetchLatest(repository: repository)) } catch { return .failure(error) }
        }
        switch outcome {
        case .success(let result):
            if let release = result.release {
                report["latest"] = describe(release)
                report["viaFallback"] = result.viaFallback
                report["updateAvailable"] = release.version > current
            } else {
                report["updateAvailable"] = false
            }
            emit(report)
            return 0
        case .failure(let error):
            report["error"] = String(describing: error)
            emit(report)
            return 1
        }
    }

    private static func verifyUpdate(zip: URL, expectedVersion: String?) -> Int32 {
        guard case .success(let own) = UpdateInstaller.identity() else {
            emit(["ok": false, "error": "bu kopya kalıcı bir kimlikle imzalı değil"])
            return 1
        }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("TekTik-dogrulama-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: work) }
        do {
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let prepared = try UpdateInstaller.verifyArchive(at: zip, in: work, identity: own,
                                                             expectedVersion: expectedVersion.flatMap(AppVersion.init), newerThan: nil)
            emit(["ok": true, "version": prepared.version.description, "signatureRequirement": own.requirementText])
            return 0
        } catch {
            emit(["ok": false, "error": String(describing: error)])
            return 1
        }
    }

    /// Elle indirilmiş paketi kurar: imza, kimlik ve "daha yeni" denetimleri ağdan kurulumdakiyle aynıdır.
    private static func installUpdate(zip: URL) -> Int32 {
        guard let current = UpdateChecker.currentVersion else {
            emit(["updated": false, "error": "sürüm okunamadı"])
            return 1
        }
        do {
            let destination: URL
            switch UpdateInstaller.installLocation() {
            case .success(let url): destination = url
            case .failure(let problem): throw UpdateInstaller.Failure.notInstallable(problem)
            }
            guard case .success(let own) = UpdateInstaller.identity() else {
                throw UpdateInstaller.Failure.notInstallable(.unsignedBuild)
            }
            let work = try UpdateInstaller.makeWorkDirectory(near: destination)
            let prepared: UpdateInstaller.Prepared
            do {
                prepared = try UpdateInstaller.verifyArchive(at: zip, in: work, identity: own, expectedVersion: nil, newerThan: current)
            } catch {
                try? FileManager.default.removeItem(at: work)
                throw error
            }
            let installed: UpdateInstaller.Installed
            do {
                installed = try UpdateInstaller.install(prepared)
            } catch UpdateInstaller.Failure.stranded(let old) {
                throw UpdateInstaller.Failure.stranded(old)   // eski paket kenarda: çalışma klasörünü SİLME
            } catch {
                UpdateInstaller.discard(prepared)
                throw error
            }
            finish(installed, from: current, to: prepared.version)
            return 0
        } catch {
            emit(["updated": false, "error": String(describing: error)])
            return 1
        }
    }

    /// Komut satırından yapılan kurulumun son adımı: sonucu yazar ve kalıntıları temizler.
    ///
    /// Bu paketten çalışan bir TekTık (menü çubuğundaki) varsa eski paket SİLİNMEZ: o süreç hâlâ eski
    /// dosyalardan çalışıyor ve kimliği onlara bağlı. Kalıntılar geçici klasörde kalır (sistem temizler);
    /// uygulamanın yanında kalan gizli kopyayı da yeni sürüm bir sonraki açılışında kaldırır.
    private static func finish(_ installed: UpdateInstaller.Installed, from current: AppVersion, to version: AppVersion) {
        let running = isRunningFromThisBundle()
        emit(["updated": true, "from": current.description, "to": version.description,
              "bundle": installed.destination.path, "restartRequired": running])
        if !running { UpdateInstaller.cleanUp(installed.cleanup) }   // süreç hemen ardından kapanıyor
    }

    /// Bu paketten çalışan başka bir TekTık süreci var mı?
    private static func isRunningFromThisBundle() -> Bool {
        guard let identifier = Bundle.main.bundleIdentifier else { return false }
        let own = Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL
        return NSRunningApplication.runningApplications(withBundleIdentifier: identifier).contains { app in
            guard app.processIdentifier != getpid(), !app.isTerminated, kill(app.processIdentifier, 0) == 0 else { return false }
            // Adresi öğrenilemiyorsa temkinli davran: çalışıyor say.
            guard let url = app.bundleURL else { return true }
            return url.resolvingSymlinksInPath().standardizedFileURL == own
        }
    }

    /// Çıkış kodu: 0 güncellendi, 2 zaten güncel, 1 hata.
    private static func updateNow() -> Int32 {
        guard let repository = UpdateChecker.repository, let current = UpdateChecker.currentVersion else {
            emit(["updated": false, "error": "güncelleme kaynağı tanımlı değil"])
            return 1
        }
        let outcome: Result<UpdateInstaller.Prepared?, Error> = wait {
            do {
                let result = try await UpdateChecker.fetchLatest(repository: repository)
                guard let release = result.release, release.version > current else { return .success(nil) }
                guard let asset = release.asset else { throw UpdateInstaller.Failure.download(.noAsset) }
                return .success(try await UpdateInstaller.prepare(release: release, asset: asset, current: current,
                                                                  download: UpdateInstaller.Download(), progress: { _ in }))
            } catch {
                return .failure(error)
            }
        }
        switch outcome {
        case .success(nil):
            emit(["updated": false, "current": current.description, "reason": "güncel"])
            return 2
        case .success(let prepared?):
            do {
                let installed = try UpdateInstaller.install(prepared)
                finish(installed, from: current, to: prepared.version)
                return 0
            } catch UpdateInstaller.Failure.stranded(let old) {
                emit(["updated": false, "error": "yarıda kaldı; çalışan kopya: \(old.path)"])
                return 1
            } catch {
                UpdateInstaller.discard(prepared)
                emit(["updated": false, "error": String(describing: error)])
                return 1
            }
        case .failure(let error):
            emit(["updated": false, "error": String(describing: error)])
            return 1
        }
    }

    @MainActor
    private static func renderSnapshots(to directory: URL, language: String?) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)

        // Kullanıcının gerçek ayarlarına dokunmamak için geçici bir tercih alanı kullan.
        let suite = "com.tektik.app.snapshots"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.removePersistentDomain(forName: suite)
        let state = AppState(defaults: defaults)
        state.settings.language = language == "en" ? .english : .turkish
        state.settings.appRules = [
            AppRule(bundleID: "com.apple.finder", displayName: "Finder"),
            AppRule(bundleID: "com.apple.Terminal", displayName: "Terminal"),
        ]
        state.loadDemoData()

        func capture(_ view: NSView, size: NSSize, name: String) {
            let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: size),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            // cacheDisplay pencere zeminini çizmez; gerçek penceredeki görünümü taklit etmek için zemini ekle.
            let backdrop = NSBox(frame: NSRect(origin: .zero, size: size))
            backdrop.boxType = .custom
            backdrop.borderWidth = 0
            backdrop.fillColor = .windowBackgroundColor
            backdrop.contentViewMargins = .zero
            view.frame = backdrop.bounds
            view.autoresizingMask = [.width, .height]
            backdrop.addSubview(view)
            window.contentView = backdrop
            window.orderFrontRegardless()
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            backdrop.layoutSubtreeIfNeeded()
            guard let rep = backdrop.bitmapImageRepForCachingDisplay(in: backdrop.bounds) else { return }
            backdrop.cacheDisplay(in: backdrop.bounds, to: rep)
            if let data = rep.representation(using: .png, properties: [:]) {
                try? data.write(to: directory.appendingPathComponent(name + ".png"))
            }
            window.orderOut(nil)
        }

        for pane in SettingsPane.allCases {
            let navigation = SettingsNavigation()
            navigation.pane = pane
            let root = SettingsRootView()
                .environmentObject(state)
                .environmentObject(state.updates)
                .environmentObject(navigation)
                .frame(width: 820, height: 640)
            capture(NSHostingView(rootView: root), size: NSSize(width: 820, height: 640), name: "settings-\(pane.rawValue)")
        }
        // Güncelleme bildirimi ve Hakkında bölmesinin "güncelleme var" hâli.
        if let version = AppVersion("1.1.0"), let page = URL(string: "https://github.com/ornek/TekTik/releases/tag/v1.1.0"),
           let assetURL = URL(string: "https://github.com/ornek/TekTik/releases/download/v1.1.0/TekTik-1.1.0.zip") {
            let demo = ReleaseInfo(version: version, tag: "v1.1.0", title: "TekTık 1.1.0",
                                   notes: T("- Sürükle-bırak sırasında pencere artık öne gelmiyor.\n- Küçük düzeltmeler.",
                                            "- Windows no longer come forward while dragging.\n- Small fixes."),
                                   pageURL: page, publishedAt: nil,
                                   asset: ReleaseAsset(name: "TekTik-1.1.0.zip", url: assetURL, size: 1_700_000, sha256: nil))
            let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
            let exported = downloads.appendingPathComponent("TekTik 1.1.0/TekTik.app")
            let phases: [(String, UpdateController.Phase, UpdateInstaller.LocationProblem?)] = [
                ("available", .available(demo), nil),
                ("available-translocated", .available(demo), .translocated),
                ("available-unsigned", .available(demo), .unsignedBuild),
                ("downloading", .downloading(demo, fraction: 0.42), nil),
                ("failed", .installFailed(demo, .signature(.invalid(errSecCSReqFailed, ""))), nil),
                ("failed-download", .installFailed(demo, .download(.status(404))), nil),
                ("manual", .manual(demo, exported: exported, reason: .location(.notWritable)), .notWritable),
                ("needs-restart", .needsRestart(demo), nil),
                ("stranded", .stranded(demo, exported), nil),
            ]
            for (name, phase, problem) in phases {
                state.updates.loadDemo(phase, problem: problem)
                let banner = UpdateBannerView(close: {}, details: {})
                    .environmentObject(state)
                    .environmentObject(state.updates)
                    .padding(20)
                capture(NSHostingView(rootView: banner), size: NSSize(width: 440, height: 250), name: "update-banner-\(name)")
            }
            state.updates.loadDemo(.available(demo))
            let navigation = SettingsNavigation()
            navigation.pane = .about
            let root = SettingsRootView()
                .environmentObject(state)
                .environmentObject(state.updates)
                .environmentObject(navigation)
                .frame(width: 820, height: 640)
            capture(NSHostingView(rootView: root), size: NSSize(width: 820, height: 640), name: "settings-about-update")
            state.updates.loadDemo(.idle)
        }
        let onboarding = OnboardingView(finish: {}).environmentObject(state)
        capture(NSHostingView(rootView: onboarding), size: NSSize(width: 580, height: 700), name: "onboarding")
        defaults.removePersistentDomain(forName: suite)
        print("anlık görüntüler: \(directory.path)")
    }
}
