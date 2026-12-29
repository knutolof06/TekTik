import AppKit
import SwiftUI
import UniformTypeIdentifiers
import TekTikCore

// MARK: - Genel

struct GeneralPane: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        Form {
            Section {
                StatusCard()
                if state.trust != .full {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(Permissions.steps.enumerated()), id: \.offset) { index, step in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text("\(index + 1).").monospacedDigit().foregroundStyle(.secondary)
                                Text(step).fixedSize(horizontal: false, vertical: true)
                            }
                            .font(.callout)
                        }
                    }
                }
            }

            Section {
                Toggle(isOn: $state.settings.enabled) {
                    Text(T("TekTık etkin", "TekTık enabled"))
                    Text(T("Pasif pencereye tek tıklama hem etkinleştirir hem işler.",
                           "One click on an inactive window both activates it and acts."))
                }
                Toggle(isOn: Binding(get: { state.loginItemEnabled }, set: { state.setLoginItem($0) })) {
                    Text(T("Oturum açılışında başlat", "Launch at login"))
                }
                .disabled(!LoginItem.isAvailable)
                if let message = state.loginItemMessage {
                    HStack(alignment: .firstTextBaseline) {
                        Label(message, systemImage: "exclamationmark.circle")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(T("Oturum Açma Öğeleri…", "Login Items…")) { LoginItem.openSystemSettings() }
                            .controlSize(.small)
                    }
                }
                Toggle(isOn: $state.settings.showMenuBarIcon) {
                    Text(T("Menü çubuğunda simge göster", "Show icon in the menu bar"))
                    Text(T("Simge gizliyken ayarlara ulaşmak için TekTık’ı yeniden aç.",
                           "When hidden, open TekTık again to reach these settings."))
                }
                Picker(T("Dil", "Language"), selection: $state.settings.language) {
                    Text(T("Sistem dili", "System language")).tag(AppLanguage.system)
                    Text("Türkçe").tag(AppLanguage.turkish)
                    Text("English").tag(AppLanguage.english)
                }
            }

            Section {
                Toggle(isOn: $state.settings.hotKeyEnabled) {
                    Text(T("Kısayolla aç/kapat", "Toggle with a shortcut"))
                    Text(T("Her yerden TekTık’ı anında açıp kapatır.", "Turns TekTık on or off from anywhere."))
                }
                LabeledContent(T("Kısayol", "Shortcut")) {
                    HotKeyRecorder(hotKey: $state.settings.hotKey)
                        .disabled(!state.settings.hotKeyEnabled)
                }
                if state.settings.hotKeyEnabled && !state.hotKeyRegistered {
                    Label(T("Bu kısayol başka bir uygulama tarafından kullanılıyor; farklı bir kısayol seç.",
                            "This shortcut is taken by another app; choose a different one."),
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
            } header: {
                Text(T("Genel kısayol", "Global shortcut"))
            }
        }
        .formStyle(.grouped)
    }
}

/// Tıklayınca bir sonraki tuş bileşimini yakalayan düğme.
struct HotKeyRecorder: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.isEnabled) private var isEnabled
    @Binding var hotKey: HotKey
    @State private var recording = false
    @State private var monitor: Any?
    /// Kaydın başladığı pencere: tuş başka bir pencereye gidiyorsa kayıt iptal edilir.
    @State private var owner = WeakWindow()

    private final class WeakWindow {
        weak var window: NSWindow?
    }

    var body: some View {
        Button(action: toggle) {
            Text(recording ? T("Tuşlara bas…  (Esc: vazgeç)", "Press keys…  (Esc cancels)") : hotKey.displayString)
                .font(.system(.body, design: .rounded).weight(.medium))
                .frame(minWidth: 150)
        }
        .buttonStyle(.bordered)
        .tint(recording ? .accentColor : nil)
        // Barındırılan pencere kapatıldığında onDisappear gelmeyebilir; pencere ve uygulama olaylarını da dinle.
        .onDisappear(perform: stop)
        // Denetim devre dışı kalırsa (ör. kısayol anahtarı kapatılırsa) kayıt da biter.
        .onChange(of: isEnabled) { enabled in if !enabled { stop() } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { stopIfOwner($0) }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { stopIfOwner($0) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in stop() }
    }

    private func stopIfOwner(_ notification: Notification) {
        guard recording, let window = notification.object as? NSWindow, window === owner.window else { return }
        stop()
    }

    private func toggle() {
        recording ? stop() : start()
    }

    private func start() {
        guard !recording else { return }
        recording = true
        owner.window = NSApp.keyWindow
        state.suspendHotKey()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Başka bir pencereye (ya da hiçbir pencereye) giden tuş: kaydı bırak, tuşu yutma.
            guard let target = event.window, target === owner.window else {
                stop()
                return event
            }
            if event.keyCode == 53 { // Esc
                stop()
                return nil
            }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            // Yanlışlıkla sıradan yazmayı engellememek için ⌘, ⌥ veya ⌃ içermeli.
            guard !flags.intersection([.command, .option, .control]).isEmpty else {
                NSSound.beep()
                return nil
            }
            hotKey = HotKey(keyCode: UInt32(event.keyCode), carbonModifiers: HotKey.carbonModifiers(from: flags))
            stop()
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        owner.window = nil
        guard recording else { return }
        recording = false
        state.resumeHotKey()
    }
}

// MARK: - Davranış

struct BehaviorPane: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        Form {
            Section {
                PaneHeader(pane: .behavior,
                           subtitle: T("TekTık yalnızca tıkladığında devreye girer; imleci gezdirmek hiçbir pencereyi öne getirmez.",
                                       "TekTık only reacts to clicks; hovering never brings a window forward."))
            }

            Section {
                Toggle(isOn: $state.settings.handleOtherApps) {
                    Text(T("Başka bir uygulamanın penceresine tıklayınca", "When clicking another app’s window"))
                    Text(T("Örn. Safari öndeyken arkadaki Finder penceresindeki bir düğmeye tıklamak.",
                           "E.g. clicking a button in a Finder window while Safari is in front."))
                }
                Toggle(isOn: $state.settings.handleSameAppWindows) {
                    Text(T("Aynı uygulamanın arkadaki penceresine tıklayınca", "When clicking a background window of the same app"))
                    Text(T("Örn. iki tarayıcı penceresi arasında geçiş yaparken. Pencere tıklama anında öne gelir; aynı uygulamanın üst üste binen iki penceresi arasında sürükle-bırak yaparken kaynak pencerenin öne gelmesini istemiyorsan bunu kapat ya da atlama tuşunu basılı tut.",
                           "E.g. switching between two browser windows. The window comes forward the moment you press; if you drag and drop between two overlapping windows of one app and do not want the source window to come forward, turn this off or hold the bypass key."))
                }
            } header: {
                Text(T("Sol tıklama", "Left click"))
            }

            Section {
                Toggle(isOn: $state.settings.handleRightClick) {
                    Text(T("Sağ tıklama da pencereyi öne getirsin", "Right click also brings the window forward"))
                    Text(T("Kapalıyken macOS’teki gibi: bağlam menüsü açılır, pencere arkada kalır.",
                           "When off, macOS behaviour: the context menu opens and the window stays behind."))
                }
                Toggle(isOn: $state.settings.handleMiddleClick) {
                    Text(T("Orta tuş da pencereyi öne getirsin", "Middle click also brings the window forward"))
                }
            } header: {
                Text(T("Diğer tuşlar", "Other buttons"))
            }

            Section {
                Picker(selection: $state.settings.raiseScope) {
                    Text(T("Yalnızca tıklanan pencere", "Only the clicked window")).tag(RaiseScope.clickedWindow)
                    Text(T("Uygulamanın tüm pencereleri", "All of the app’s windows")).tag(RaiseScope.allWindows)
                } label: {
                    Text(T("Öne gelen", "Bring forward"))
                    Text(T("“Yalnızca tıklanan pencere” diğer pencere dizilimini bozmaz.",
                           "“Only the clicked window” leaves your other window stacking untouched."))
                }
                Picker(selection: $state.settings.bypassModifier) {
                    Text(T("Yok", "None")).tag(BypassModifier.none)
                    Text("⌘ Command").tag(BypassModifier.command)
                    Text("⌥ Option").tag(BypassModifier.option)
                    Text("⌃ Control").tag(BypassModifier.control)
                    Text("⇧ Shift").tag(BypassModifier.shift)
                    Text("fn / 🌐").tag(BypassModifier.function)
                } label: {
                    Text(T("Atlama tuşu", "Bypass key"))
                    Text(T("Bu tuşu basılı tutarak tıklarsan TekTık karışmaz. ⌘ önerilir: macOS’te ⌘-tıklama arkadaki pencereyi öne getirmeden kullanmanı sağlar.",
                           "Hold this key while clicking and TekTık stays out of the way. ⌘ is recommended: in macOS ⌘-click lets you use a background window without raising it."))
                }
            } header: {
                Text(T("Ayrıntılar", "Details"))
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Uygulamalar

struct AppsPane: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        Form {
            Section {
                PaneHeader(pane: .apps,
                           subtitle: T("TekTık’ın hangi uygulamaların pencerelerinde çalışacağını seç.",
                                       "Choose which apps’ windows TekTık works on."))
            }

            Section {
                Picker(T("Kip", "Mode"), selection: $state.settings.appListMode) {
                    Text(T("Listedekiler hariç her yerde", "Everywhere except listed")).tag(AppListMode.everywhereExcept)
                    Text(T("Yalnızca listedekilerde", "Only in listed apps")).tag(AppListMode.onlyListed)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Text(state.settings.appListMode == .everywhereExcept
                     ? T("Listedeki uygulamaların pencerelerine tıkladığında TekTık karışmaz (ör. oyunlar, uzak masaüstü).",
                         "TekTık stays out of the way when you click windows of the listed apps (e.g. games, remote desktops).")
                     : T("TekTık yalnızca listedeki uygulamaların pencerelerinde devreye girer.",
                         "TekTık only steps in for windows of the listed apps."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Section {
                if state.settings.appRules.isEmpty {
                    HStack {
                        Spacer()
                        VStack(spacing: 6) {
                            Image(systemName: "square.stack.3d.up.slash")
                                .font(.title2)
                                .foregroundStyle(.tertiary)
                            Text(T("Liste boş", "The list is empty")).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 14)
                        Spacer()
                    }
                } else {
                    ForEach(state.settings.appRules) { rule in
                        HStack(spacing: 10) {
                            AppIconView(bundleID: rule.bundleID, size: 26)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(rule.displayName)
                                Text(rule.bundleID).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button {
                                state.removeRule(bundleID: rule.bundleID)
                            } label: {
                                Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help(T("Listeden çıkar", "Remove from the list"))
                        }
                    }
                }
            } header: {
                HStack {
                    Text(T("Uygulamalar", "Apps"))
                    Spacer()
                    addMenu
                }
            }
        }
        .formStyle(.grouped)
    }

    private var addMenu: some View {
        Menu {
            let candidates = runningCandidates()
            if candidates.isEmpty {
                Text(T("Eklenecek açık uygulama yok", "No running apps to add"))
            } else {
                Section(T("Açık uygulamalar", "Running apps")) {
                    ForEach(candidates, id: \.bundleID) { app in
                        Button(app.name) { state.addRule(bundleID: app.bundleID, displayName: app.name) }
                    }
                }
            }
            Divider()
            Button(T("Diğer uygulama seç…", "Choose another app…"), action: chooseApp)
        } label: {
            Label(T("Ekle", "Add"), systemImage: "plus")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private func runningCandidates() -> [(bundleID: String, name: String)] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> (bundleID: String, name: String)? in
                guard let id = app.bundleIdentifier, !state.isListed(bundleID: id) else { return nil }
                return (id, app.localizedName ?? id)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = T("Ekle", "Add")
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else { continue }
            let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? url.deletingPathExtension().lastPathComponent
            state.addRule(bundleID: id, displayName: name)
        }
    }
}

// MARK: - Görsel geri bildirim

struct FeedbackPane: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        Form {
            Section {
                PaneHeader(pane: .feedback,
                           subtitle: T("TekTık bir tıklamayı kurtardığında imlecin altında kısa bir işaret gösterir.",
                                       "Shows a brief mark under the pointer whenever TekTık rescues a click."))
            }

            Section {
                Picker(T("Stil", "Style"), selection: $state.settings.rippleStyle) {
                    Text(T("Kapalı", "Off")).tag(RippleStyle.off)
                    Text(T("Halka", "Ring")).tag(RippleStyle.ring)
                    Text(T("Nabız", "Pulse")).tag(RippleStyle.pulse)
                }
                .pickerStyle(.segmented)

                HStack {
                    Text(T("Rengi sistemin vurgu renginden alır. “Hareketi azalt” açıkken gösterilmez.",
                           "Uses the system accent colour. Hidden while “Reduce motion” is on."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(T("Önizle", "Preview")) {
                        let mouse = NSEvent.mouseLocation
                        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
                        state.previewRipple(at: CGPoint(x: mouse.x, y: primaryHeight - mouse.y),
                                            style: state.settings.rippleStyle)
                    }
                    .disabled(state.settings.rippleStyle == .off)
                }
            }
        }
        .formStyle(.grouped)
    }
}
