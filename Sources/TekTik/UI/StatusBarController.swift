import AppKit
import Combine
import TekTikCore

/// Menü çubuğu simgesi ve menüsü.
@MainActor
final class StatusBarController: NSObject, NSMenuDelegate {
    private let state: AppState
    private var item: NSStatusItem?
    private var cancellables = Set<AnyCancellable>()

    var onOpenSettings: ((SettingsPane?) -> Void)?
    var onOpenOnboarding: (() -> Void)?
    var onShowUpdate: (() -> Void)?

    init(state: AppState) {
        self.state = state
        super.init()
        // Durumu etkileyen her yayın sonrasında simgeyi tazele (değerler yerleştikten sonra).
        state.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)
        refresh()
    }

    private func refresh() {
        if state.settings.showMenuBarIcon {
            if item == nil {
                let created = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
                created.behavior = []
                let menu = NSMenu()
                menu.delegate = self
                menu.autoenablesItems = false
                created.menu = menu
                item = created
            }
            updateIcon()
        } else if let existing = item {
            NSStatusBar.system.removeStatusItem(existing)
            item = nil
        }
    }

    private func updateIcon() {
        guard let button = item?.button else { return }
        let symbol: String
        let dimmed: Bool
        switch state.status {
        case .active: symbol = "cursorarrow.click.2"; dimmed = false
        case .paused: symbol = "pause.circle"; dimmed = false
        case .disabled: symbol = "cursorarrow"; dimmed = true
        case .needsPermission, .limitedPermission, .engineFailed, .unsupported:
            symbol = "exclamationmark.triangle"; dimmed = false
        }
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "TekTık")?
            .withSymbolConfiguration(config)
            ?? NSImage(systemSymbolName: "cursorarrow", accessibilityDescription: "TekTık")
        image?.isTemplate = true
        button.image = image
        button.appearsDisabled = dimmed
        button.toolTip = "TekTık — " + state.statusTitle
    }

    // MARK: NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let header = NSMenuItem(title: state.statusTitle, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        let today = state.stats.count(on: Date())
        if today > 0 {
            let line = NSMenuItem(title: T("Bugün \(today) ikinci tıklamadan kurtuldun", "Spared you \(today) second clicks today"),
                                  action: nil, keyEquivalent: "")
            line.isEnabled = false
            menu.addItem(line)
        }
        menu.addItem(.separator())

        if let release = state.updates.availableRelease {
            let update = make(T("TekTık \(release.version) hazır — Yükle…", "TekTık \(release.version) is available — Install…"),
                              #selector(showUpdate))
            update.image = NSImage(systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: nil)
            menu.addItem(update)
            menu.addItem(.separator())
        } else if case .needsRestart(let release) = state.updates.phase {
            let update = make(T("TekTık \(release.version) kuruldu — yeniden başlatılmalı…", "TekTık \(release.version) installed — restart needed…"),
                              #selector(showUpdate))
            update.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)
            menu.addItem(update)
            menu.addItem(.separator())
        } else if case .stranded = state.updates.phase {
            let update = make(T("Güncelleme yarıda kaldı…", "The update was interrupted…"), #selector(showUpdate))
            update.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
            menu.addItem(update)
            menu.addItem(.separator())
        }

        switch state.status {
        case .needsPermission, .limitedPermission:
            menu.addItem(make(T("İzin Ver…", "Grant Access…"), #selector(grantAccess)))
            menu.addItem(.separator())
        case .engineFailed:
            menu.addItem(make(T("TekTık’ı Yeniden Başlat", "Restart TekTık"), #selector(relaunch)))
            menu.addItem(.separator())
        default:
            break
        }

        let toggle = make(T("TekTık Etkin", "TekTık Enabled"), #selector(toggleEnabled))
        toggle.state = (state.settings.enabled && !state.settings.isPaused(at: Date())) ? .on : .off
        if state.settings.hotKeyEnabled, state.hotKeyRegistered {
            toggle.keyEquivalent = state.settings.hotKey.menuKeyEquivalent
            toggle.keyEquivalentModifierMask = state.settings.hotKey.cocoaModifiers
        }
        menu.addItem(toggle)

        if state.settings.isPaused(at: Date()) {
            menu.addItem(make(T("Şimdi Sürdür", "Resume Now"), #selector(resume)))
        } else {
            let pause = NSMenuItem(title: T("Duraklat", "Pause"), action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for (minutes, title) in [(5, T("5 dakika", "5 minutes")), (15, T("15 dakika", "15 minutes")),
                                     (60, T("1 saat", "1 hour")), (180, T("3 saat", "3 hours"))] {
                let entry = make(title, #selector(pauseFor(_:)))
                entry.tag = minutes
                sub.addItem(entry)
            }
            pause.submenu = sub
            pause.isEnabled = state.settings.enabled
            menu.addItem(pause)
        }

        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != getpid(),
           let bundleID = front.bundleIdentifier {
            let name = front.localizedName ?? bundleID
            let listed = state.isListed(bundleID: bundleID)
            let title: String
            switch state.settings.appListMode {
            case .everywhereExcept:
                title = T("“\(name)” pencerelerinde çalışma", "Don’t work in “\(name)” windows")
            case .onlyListed:
                title = T("“\(name)” pencerelerinde çalış", "Work in “\(name)” windows")
            }
            let rule = make(title, #selector(toggleFrontAppRule(_:)))
            rule.state = listed ? .on : .off
            rule.representedObject = [bundleID, name]
            menu.addItem(rule)
        }

        menu.addItem(.separator())
        menu.addItem(make(T("Ayarlar…", "Settings…"), #selector(openSettings), key: ","))
        menu.addItem(make(T("Deneme Alanı…", "Test Lab…"), #selector(openLab)))
        menu.addItem(make(T("İstatistikler…", "Statistics…"), #selector(openStats)))
        menu.addItem(make(T("Karşılama Ekranı…", "Welcome Screen…"), #selector(openOnboarding)))
        menu.addItem(.separator())
        menu.addItem(make(T("TekTık Hakkında", "About TekTık"), #selector(openAbout)))
        menu.addItem(make(T("TekTık’tan Çık", "Quit TekTık"), #selector(quit), key: "q"))
    }

    private func make(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        item.isEnabled = true
        return item
    }

    // MARK: Eylemler

    @objc private func toggleEnabled() { state.toggleEnabled() }
    @objc private func resume() { state.resume() }
    @objc private func pauseFor(_ sender: NSMenuItem) { state.pause(minutes: sender.tag) }
    @objc private func grantAccess() { state.requestAccessibility() }
    @objc private func relaunch() { state.relaunch() }
    @objc private func openSettings() { onOpenSettings?(nil) }
    @objc private func openLab() { onOpenSettings?(.lab) }
    @objc private func openStats() { onOpenSettings?(.stats) }
    @objc private func openAbout() { onOpenSettings?(.about) }
    @objc private func openOnboarding() { onOpenOnboarding?() }
    @objc private func showUpdate() { onShowUpdate?() }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func toggleFrontAppRule(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2 else { return }
        state.toggleRule(bundleID: pair[0], displayName: pair[1])
    }
}
