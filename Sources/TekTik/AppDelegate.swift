import AppKit
import TekTikCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var state: AppState!
    private var statusBar: StatusBarController!
    private var settingsWindow: SettingsWindowController!
    private var onboarding: OnboardingWindowController!
    private var updateBanner: UpdateBannerController!
    private var terminationSignal: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        state = AppState()
        settingsWindow = SettingsWindowController(state: state)
        onboarding = OnboardingWindowController(state: state)
        statusBar = StatusBarController(state: state)
        statusBar.onOpenSettings = { [weak self] pane in self?.settingsWindow.show(pane: pane) }
        statusBar.onOpenOnboarding = { [weak self] in self?.onboarding.show() }
        updateBanner = UpdateBannerController(state: state, updates: state.updates)
        updateBanner.onShowDetails = { [weak self] in self?.settingsWindow.show(pane: .about) }
        statusBar.onShowUpdate = { [weak self] in self?.updateBanner.show() }
        // Yeni sürüm bulunduğunda sor: "güncelleme var, yüklemek ister misin?"
        state.updates.onAnnounce = { [weak self] _ in
            self?.updateBanner.show()
            #if TEKTIK_TEST_HOOKS
            // Yalnızca sınama derlemelerinde (Scripts/build-app.sh, TEKTIK_TEST_HOOKS=1) bulunur; yayımlanan
            // derlemelerde bu kod YOKTUR. Bu ortam değişkeniyle başlatılan sınama kopyası, bulduğu güncellemeyi
            // "Yükle" tıklaması olmadan kurar (doğrulamalar aynıdır); yeniden başlatma akışını sınamak içindir.
            if ProcessInfo.processInfo.environment["TEKTIK_TEST_AUTOINSTALL"] == "1" { self?.state.updates.install() }
            #endif
        }
        // Kurulum bir hata ya da "elle kur" sonucuyla bittiyse (pencere bu arada kapatılmış olsa da) göster.
        state.updates.onOutcome = { [weak self] in self?.updateBanner.show() }
        installMainMenu()
        installTerminationHandler()

        DistributedNotificationCenter.default().addObserver(self, selector: #selector(showSettingsRequested),
                                                            name: showSettingsNotification, object: nil)

        state.start()
        if state.updates.updatedFrom != nil {
            // Az önce güncellendik: açılış yerleşince kısa bir bilgi göster. Karar gerektirmeyen bir bilgi
            // olduğu için ekranda asılı kalmaz; bir süre sonra kendiliğinden kapanır.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.updateBanner.show() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 13.5) { [weak self] in self?.state.updates.acknowledgeUpdated() }
        }

        if !state.settings.hasCompletedOnboarding || !state.accessibilityGranted {
            onboarding.show()
        } else if !state.settings.showMenuBarIcon {
            // Simge gizliyken uygulamaya ulaşmanın tek yolu pencereyi açmak. Oturum açılışında kendiliğinden
            // başlatıldıysa pencere açılmaz (uygulamayı yeniden açmak ayarları her zaman gösterir)…
            if Self.launchedAsLoginItem {
                // …ama TekTık çalışamıyorsa sessiz kalmak yanlış olur. Açılıştaki geçici durumlar geçsin
                // diye kısa bir süre bekleyip yeniden bak.
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
                    guard let self, !self.state.settings.showMenuBarIcon else { return }
                    switch self.state.status {
                    case .active, .disabled, .paused: break
                    case .needsPermission, .limitedPermission, .engineFailed, .unsupported: self.settingsWindow.show()
                    }
                }
            } else {
                settingsWindow.show()
            }
        }
    }

    /// `kill` / `pkill` ile gelen SIGTERM'de de düzgün kapan (istatistikleri kaydet, musluğu kaldır).
    private func installTerminationHandler() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { NSApp.terminate(nil) }
        source.resume()
        terminationSignal = source
    }

    /// Bu açılış, oturum açma öğesi olarak mı yapıldı? Emin olunamıyorsa `false` (pencere açılır).
    private static var launchedAsLoginItem: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventClass == kCoreEventClass, event.eventID == kAEOpenApplication else { return false }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    @objc private func showSettingsRequested() {
        settingsWindow.show()
    }

    /// Uygulama zaten açıkken yeniden açılırsa (Finder/Spotlight) ayarları göster.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settingsWindow.show()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        state?.shutdown()
        // En son adım: güncelleme kurulduysa eski paketi sil (bundan sonra hiçbir kaynak yüklenmemeli).
        state?.updates.performExitCleanup()
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    /// Menü çubuğu uygulaması olsak da ⌘W, ⌘Q, ⌘C/⌘V gibi kısayolların pencerelerimizde çalışması için.
    private func installMainMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: T("TekTık’tan Çık", "Quit TekTık"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: T("Düzen", "Edit"))
        edit.addItem(withTitle: T("Kes", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: T("Kopyala", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: T("Yapıştır", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: T("Tümünü Seç", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let window = NSMenu(title: T("Pencere", "Window"))
        window.addItem(withTitle: T("Kapat", "Close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(withTitle: T("Küçült", "Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowItem.submenu = window
        main.addItem(windowItem)

        NSApp.mainMenu = main
    }
}
