import AppKit
import Charts
import SwiftUI
import TekTikCore

// MARK: - Deneme Alanı

@MainActor
final class LabModel: ObservableObject {
    enum Result: Equatable {
        case none
        /// Pencere pasifti, TekTık etkinleştirdi ve tıklama ilk seferde işledi.
        case rescued(latencyMs: Double?, confirmed: Bool)
        /// Pencere zaten etkindi; sıradan bir tıklama.
        case direct
        /// Tıklama yalnızca pencereyi etkinleştirdi, alana ulaşmadı (macOS’in standart davranışı).
        case swallowed
    }

    @Published var rescued = 0
    @Published var direct = 0
    @Published var swallowed = 0
    @Published var last: Result = .none
    @Published var flash = 0

    func reset() {
        rescued = 0
        direct = 0
        swallowed = 0
        last = .none
    }
}

/// İlk tıklamayı bilerek KABUL ETMEYEN alan: pasif pencerede macOS bu alana yapılan ilk tıklamayı yutar.
/// TekTık çalışıyorsa tıklama yine de ilk seferde `mouseDown`a ulaşır.
final class LabPadNSView: NSView {
    /// Alana ulaşan basışın olay numarasıyla çağrılır.
    var onDelivered: ((Int) -> Void)?
    var onSwallowed: (() -> Void)?

    private var monitor: Any?
    private var pendingEventNumber: Int?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeMonitor()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            self?.observe(event)
            return event
        }
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    private func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// Uygulamaya ulaşan her sol tıklamayı, AppKit "ilk tıklama" süzgecini uygulamadan ÖNCE görür.
    private func observe(_ event: NSEvent) {
        guard let window, event.window === window else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else { return }
        let number = event.eventNumber
        pendingEventNumber = number
        // Olay işlendikten sonra hâlâ beklemedeyse mouseDown'a hiç ulaşmamış, yani yutulmuştur.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pendingEventNumber == number else { return }
            self.pendingEventNumber = nil
            self.onSwallowed?()
        }
    }

    override func mouseDown(with event: NSEvent) {
        pendingEventNumber = nil
        onDelivered?(event.eventNumber)
    }
}

struct LabPad: NSViewRepresentable {
    let onDelivered: (Int) -> Void
    let onSwallowed: () -> Void

    func makeNSView(context: Context) -> LabPadNSView {
        let view = LabPadNSView()
        view.onDelivered = onDelivered
        view.onSwallowed = onSwallowed
        return view
    }

    func updateNSView(_ nsView: LabPadNSView, context: Context) {
        nsView.onDelivered = onDelivered
        nsView.onSwallowed = onSwallowed
    }
}

struct LabPane: View {
    @EnvironmentObject private var state: AppState
    @StateObject private var model = LabModel()

    var body: some View {
        Form {
            Section {
                PaneHeader(pane: .lab,
                           subtitle: T("TekTık’ın gerçekten çalıştığını kendi gözünle gör.",
                                       "See for yourself that TekTık really works."))
            }

            if let notice = exclusionNotice {
                Section {
                    Label {
                        Text(T("Geçerli ayarlarınla TekTık bu pencereye karışmıyor (\(notice)); bu yüzden buradaki deneme ilk tıklamayı kurtaramaz.",
                               "With your current settings TekTık leaves this window alone (\(notice)), so the test here cannot rescue the first click."))
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "info.circle.fill").foregroundStyle(.orange)
                    }
                }
            }

            Section {
                step(1, T("Başka bir uygulamaya geç (ör. Finder’a tıkla). Bu pencere görünür ama pasif kalsın.",
                          "Switch to another app (e.g. click Finder). Keep this window visible but inactive."))
                step(2, T("Aşağıdaki alana yalnızca BİR kez tıkla.", "Click the pad below exactly ONCE."))
                step(3, T("Sayaç ilk tıklamada artıyorsa TekTık görevini yapıyor. TekTık’ı kapatıp aynısını denersen ilk tıklamanın yutulduğunu görürsün.",
                          "If the counter goes up on that first click, TekTık is doing its job. Turn TekTık off and repeat to watch the first click get swallowed."))
            } header: {
                Text(T("Nasıl denenir", "How to test"))
            }

            Section {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.accentColor.opacity(0.10))
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.55), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                    VStack(spacing: 6) {
                        Text("\(model.rescued + model.direct)")
                            .font(.system(size: 44, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                        Text(T("Bu alana ulaşan tıklama", "Clicks that reached this pad"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .allowsHitTesting(false)
                    LabPad(onDelivered: { delivered(eventNumber: $0) }, onSwallowed: swallowed)
                }
                .frame(height: 150)
                .scaleEffect(model.flash % 2 == 1 ? 0.985 : 1)
                .animation(.spring(response: 0.22, dampingFraction: 0.55), value: model.flash)

                resultBanner

                HStack(spacing: 18) {
                    counter(T("Tek tıkla kurtarılan", "Rescued in one click"), model.rescued, .green)
                    counter(T("Normal tıklama", "Regular clicks"), model.direct, .blue)
                    counter(T("Yutulan ilk tıklama", "Swallowed first clicks"), model.swallowed, .orange)
                    Spacer()
                    Button(T("Sıfırla", "Reset")) { model.reset() }
                        .controlSize(.small)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 18, height: 18)
                .background(Circle().fill(Color.teal))
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func counter(_ title: String, _ value: Int, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("\(value)").font(.title3.weight(.semibold)).monospacedDigit().foregroundStyle(color)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var resultBanner: some View {
        switch model.last {
        case .none:
            Label(T("Henüz tıklama yok.", "No clicks yet."), systemImage: "hand.point.up.left")
                .foregroundStyle(.secondary)
        case .rescued(let latency, let confirmed):
            Label {
                Text(T("Tek tıkla işledi — pencere pasifti, TekTık etkinleştirip tıklamayı iletti",
                       "Worked in one click — the window was inactive, TekTık activated it and delivered the click")
                     + (latency.map { String(format: " (%.0f ms)", $0) } ?? "")
                     + (confirmed ? "." : T(". Etkinleşme süre içinde doğrulanamadı ama tıklama yine de ulaştı; sık olursa Gelişmiş’ten “En uzun bekleme”yi artır.",
                                            ". Activation was not confirmed in time, but the click still got through; if this happens often, raise “Maximum wait” in Advanced.")))
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
            }
        case .direct:
            Label {
                Text(T("Normal tıklama — pencere zaten etkindi. Denemek için önce başka bir uygulamaya geç.",
                       "Regular click — the window was already active. Switch to another app first to test."))
            } icon: {
                Image(systemName: "cursorarrow.click").foregroundStyle(.blue)
            }
        case .swallowed:
            Label {
                Text(T("İlk tıklama yutuldu — yalnızca pencere etkinleşti. ", "The first click was swallowed — it only activated the window. ")
                     + swallowCause)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "xmark.octagon.fill").foregroundStyle(.orange)
            }
        }
    }

    /// TekTık'ın kendi penceresi geçerli kuralların dışında kalıyorsa nedenini söyler.
    private var exclusionNotice: String? {
        let s = state.settings
        if !s.isAppAllowed(bundleID: Bundle.main.bundleIdentifier) {
            return T("uygulama listesi TekTık’ı kapsam dışı bırakıyor", "the app list excludes TekTık itself")
        }
        if !s.handleOtherApps {
            return T("“başka uygulamaların pencereleri” kapalı", "“windows of other apps” is turned off")
        }
        return nil
    }

    private var swallowCause: String {
        switch state.status {
        case .needsPermission, .limitedPermission:
            return T("TekTık’ın izni eksik.", "TekTık is missing its permission.")
        case .engineFailed:
            return T("Tıklama dinleyicisi çalışmıyor; TekTık’ı yeniden başlat.", "The click listener is not running; restart TekTık.")
        case .unsupported:
            return T("Bu macOS sürümü desteklenmiyor.", "This macOS version is not supported.")
        case .disabled:
            return T("TekTık kapalı.", "TekTık is off.")
        case .paused:
            return T("TekTık duraklatılmış.", "TekTık is paused.")
        case .active:
            if let notice = exclusionNotice {
                return T("Neden: \(notice).", "Reason: \(notice).")
            }
            return T("Atlama tuşu basılı olabilir ya da etkinleştirme süresinde doğrulanamadı; Gelişmiş › Tanılama günlüğü nedeni gösterir.",
                     "The bypass key may have been held, or activation was not confirmed in time; Advanced › Diagnostics shows the reason.")
        }
    }

    private func delivered(eventNumber: Int) {
        model.flash += 1
        let clickTime = Date()
        // Motorun olayı ana kuyruğa tıklamadan biraz sonra düşebilir; sınıflandırmayı kısa bir gecikmeyle yap.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            model.flash += 1
            if let activation = state.consumeOwnActivation(eventNumber: eventNumber, clickTime: clickTime) {
                model.rescued += 1
                model.last = .rescued(latencyMs: activation.latencyMs, confirmed: activation.confirmed)
            } else {
                model.direct += 1
                model.last = .direct
            }
        }
    }

    private func swallowed() {
        model.swallowed += 1
        model.last = .swallowed
    }
}

// MARK: - İstatistikler

struct StatsPane: View {
    @EnvironmentObject private var state: AppState
    @State private var confirmReset = false

    private struct DayPoint: Identifiable {
        let day: Date
        let count: Int
        var id: Date { day }
    }

    var body: some View {
        let stats = state.stats
        let today = Date()
        let points = stats.lastDays(14, endingAt: today).map { DayPoint(day: $0.day, count: $0.count) }

        Form {
            Section {
                PaneHeader(pane: .stats,
                           subtitle: T("TekTık’ın seni kaç “ikinci tıklama”dan kurtardığı.",
                                       "How many “second clicks” TekTık has spared you."))
            }

            Section {
                HStack(spacing: 12) {
                    StatTile(title: T("Bugün", "Today"), value: "\(stats.count(on: today))", symbol: "sun.max.fill", tint: .orange)
                    StatTile(title: T("Toplam", "All time"), value: "\(stats.total)", symbol: "sum", tint: .blue)
                    StatTile(title: T("Ort. etkinleştirme", "Avg. activation"),
                             value: stats.averageLatencyMs.map { String(format: "%.0f ms", $0) } ?? "—",
                             symbol: "bolt.fill", tint: .yellow)
                    StatTile(title: T("Kazanılan süre", "Time saved"), value: Self.duration(stats.secondsSaved),
                             symbol: "hourglass", tint: .green)
                }
                .padding(.vertical, 4)
            }

            Section {
                Chart(points) { point in
                    BarMark(x: .value(T("Gün", "Day"), point.day, unit: .day),
                            y: .value(T("Tıklama", "Clicks"), point.count))
                        .foregroundStyle(Color.accentColor.gradient)
                        .cornerRadius(3)
                }
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day, count: 2)) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                    }
                }
                .frame(height: 170)
                .padding(.vertical, 6)
            } header: {
                Text(T("Son 14 gün", "Last 14 days"))
            }

            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        if let first = stats.firstUse {
                            Text(T("İlk kullanım: ", "First used: ") + first.formatted(.dateTime.day().month(.wide).year().locale(L10n.locale)))
                        }
                        Text(T("Doğrulanamayan etkinleştirme: \(stats.timeouts)", "Unconfirmed activations: \(stats.timeouts)"))
                        Text(T("“Kazanılan süre”, kurtarılan her tıklama için \(String(format: "%.1f", Stats.secondsSavedPerClick)) sn varsayar. İstatistikler yalnızca bu Mac’te saklanır.",
                               "“Time saved” assumes \(String(format: "%.1f", Stats.secondsSavedPerClick)) s per rescued click. Statistics never leave this Mac."))
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    Spacer()
                    Button(T("İstatistikleri Sıfırla…", "Reset Statistics…"), role: .destructive) { confirmReset = true }
                        .confirmationDialog(T("Tüm istatistikler silinsin mi?", "Erase all statistics?"),
                                            isPresented: $confirmReset) {
                            Button(T("Sıfırla", "Reset"), role: .destructive) { state.resetStats() }
                            Button(T("Vazgeç", "Cancel"), role: .cancel) {}
                        }
                }
            }
        }
        .formStyle(.grouped)
    }

    static func duration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return T("\(total) sn", "\(total) s") }
        if total < 3600 { return T("\(total / 60) dk \(total % 60) sn", "\(total / 60) m \(total % 60) s") }
        return T("\(total / 3600) sa \((total % 3600) / 60) dk", "\(total / 3600) h \((total % 3600) / 60) m")
    }
}

private struct StatTile: View {
    let title: String
    let value: String
    let symbol: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 18, height: 18, alignment: .leading)
            Text(value)
                .font(.system(size: 22, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
    }
}

// MARK: - Gelişmiş

struct AdvancedPane: View {
    @EnvironmentObject private var state: AppState
    @State private var onlyInterventions = false
    @State private var confirmReset = false
    @State private var copied = false

    var body: some View {
        Form {
            Section {
                PaneHeader(pane: .advanced,
                           subtitle: T("Zamanlama ince ayarları, izin sorun giderme ve tanılama günlüğü.",
                                       "Timing fine-tuning, permission troubleshooting and the diagnostics log."))
            }

            Section {
                sliderRow(title: T("En uzun bekleme", "Maximum wait"),
                          detail: T("Hedef pencerenin etkinleştiği doğrulanana kadar tıklama en fazla bu kadar bekletilir. Çoğu zaman birkaç milisaniyede biter; süre dolarsa tıklama yine de iletilir.",
                                    "The click is held at most this long while the target window confirms it is active. Usually done in a few milliseconds; when time runs out the click is delivered anyway."),
                          value: Binding(get: { Double(state.settings.activationTimeoutMs) },
                                         set: { state.settings.activationTimeoutMs = Int($0) }),
                          range: Double(Settings.activationTimeoutRange.lowerBound)...Double(Settings.activationTimeoutRange.upperBound),
                          step: 10)
                sliderRow(title: T("Ek yerleşme süresi", "Extra settle time"),
                          detail: T("Bazı uygulamalar etkinleştikten hemen sonraki tıklamayı kaçırıyorsa birkaç milisaniye ekle.",
                                    "Add a few milliseconds if some app still misses the click right after activating."),
                          value: Binding(get: { Double(state.settings.settleDelayMs) },
                                         set: { state.settings.settleDelayMs = Int($0) }),
                          range: Double(Settings.settleDelayRange.lowerBound)...Double(Settings.settleDelayRange.upperBound),
                          step: 2)
                Picker(selection: $state.settings.focusMethod) {
                    Text(T("Hızlı (önerilen)", "Fast (recommended)")).tag(FocusMethod.fast)
                    Text(T("Uyumlu", "Compatible")).tag(FocusMethod.compatible)
                } label: {
                    Text(T("Etkinleştirme yöntemi", "Activation method"))
                    Text(T("“Hızlı”, pencere sunucusu üzerinden doğrudan hedef pencereyi etkinleştirir ve gerekirse kendiliğinden uyumlu yola düşer. “Uyumlu”, Erişilebilirlik çağrılarıyla pencereyi tıklamadan önce öne getirir; bir uygulama sorun çıkarırsa bunu dene. Etkin uygulamanın arka plandaki pencereleri ve “tüm pencereler öne gelsin” seçeneği her zaman uyumlu yolu kullanır.",
                           "“Fast” activates the exact window through the window server and falls back by itself when needed. “Compatible” uses Accessibility calls and raises the window before the click; try it if some app misbehaves. Background windows of the active app, and the “bring all windows forward” option, always use the compatible path."))
                }
                if state.settings.focusMethod == .fast, state.accessibilityGranted, !state.fastPathReady {
                    Label {
                        Text(PrivateAPI.canFocusByWindowID
                             ? T("Hızlı yol şu an kullanılamıyor (olay gönderme erişimi etkin değil ya da olay kayıtları reddedildi); uyumlu yol kullanılıyor. İzni yeni verdiysen TekTık’ı yeniden başlatmak genellikle yeter.",
                                 "The fast path is unavailable right now (event-posting access is not active, or event records were rejected); the compatible path is in use. If you just granted access, restarting TekTık usually fixes it.")
                             : T("Hızlı yol bu macOS sürümünde kullanılamıyor (gereken sistem çağrıları yok); uyumlu yol kullanılıyor.",
                                 "The fast path is not available on this macOS version (the system calls it needs are missing); the compatible path is in use."))
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "info.circle.fill").foregroundStyle(.orange)
                    }
                    .font(.callout)
                }
            } header: {
                Text(T("Zamanlama ve yöntem", "Timing and method"))
            }

            Section {
                HStack {
                    Label(permissionLabel,
                          systemImage: state.accessibilityGranted ? "checkmark.shield.fill" : "xmark.shield.fill")
                        .foregroundStyle(state.accessibilityGranted ? .green : (state.trust == .limited ? .orange : .red))
                    Spacer()
                    Button(T("Sistem Ayarlarını Aç…", "Open System Settings…")) { Permissions.openSettings() }
                }
                HStack {
                    Text(Permissions.path)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(T("TekTık’ı Yeniden Başlat", "Restart TekTık")) { state.relaunch() }
                        .controlSize(.small)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(T("İzin verili göründüğü hâlde çalışmıyorsa (ör. uygulamayı yeniden derledikten sonra) kaydı sıfırlayıp yeniden izin ver:",
                           "If it looks granted but does not work (e.g. after rebuilding the app), reset the entry and grant access again:"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    HStack {
                        Text(Permissions.resetCommand)
                            .font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled)
                        Spacer()
                        Button(copied ? T("Kopyalandı", "Copied") : T("Kopyala", "Copy")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(Permissions.resetCommand, forType: .string)
                            copied = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                        }
                        .controlSize(.small)
                    }
                }
            } header: {
                Text(T("İzinler", "Permissions"))
            }

            Section {
                Toggle(isOn: $state.settings.diagnosticsEnabled) {
                    Text(T("Tanılama günlüğü tut", "Keep a diagnostics log"))
                    Text(T("Son tıklamalarda TekTık’ın ne yaptığını ve nedenini gösterir. Yalnızca bellekte tutulur; tıklamanın içeriği kaydedilmez.",
                           "Shows what TekTık did for recent clicks and why. Kept in memory only; nothing about click content is recorded."))
                }
                if state.settings.diagnosticsEnabled {
                    HStack {
                        Toggle(T("Yalnızca müdahaleleri göster", "Show interventions only"), isOn: $onlyInterventions)
                            .toggleStyle(.checkbox)
                        Spacer()
                        Button(T("Temizle", "Clear")) { state.clearDiagnostics() }
                            .controlSize(.small)
                            .disabled(state.diagnostics.isEmpty)
                    }
                    DiagnosticsList(entries: filteredEntries)
                }
            } header: {
                Text(T("Tanılama", "Diagnostics"))
            }

            Section {
                HStack {
                    Text(T("Tüm ayarları ilk hâline döndür (istatistikler korunur).",
                           "Restore every setting to its default (statistics are kept)."))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(T("Ayarları Sıfırla…", "Reset Settings…"), role: .destructive) { confirmReset = true }
                        .confirmationDialog(T("Tüm ayarlar varsayılana dönsün mü?", "Restore all settings to defaults?"),
                                            isPresented: $confirmReset) {
                            Button(T("Sıfırla", "Reset"), role: .destructive) { state.resetSettings() }
                            Button(T("Vazgeç", "Cancel"), role: .cancel) {}
                        }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var permissionLabel: String {
        switch state.trust {
        case .full: return T("İzin verildi (tüm uygulamalar)", "Access granted (all apps)")
        case .limited: return T("Yalnızca seçili uygulamalar için izin var", "Access limited to chosen apps")
        case .none: return T("İzin yok", "No access")
        }
    }

    private var filteredEntries: [DiagnosticEntry] {
        let all = state.diagnostics.reversed()
        guard onlyInterventions else { return Array(all) }
        return all.filter {
            if case .passed = $0.outcome { return false }
            return true
        }
    }

    private func sliderRow(title: String, detail: String, value: Binding<Double>,
                           range: ClosedRange<Double>, step: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int(value.wrappedValue)) ms")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            // Adım, çentik çizdirmemek için burada uygulanır (sürekli kaydırıcı + yuvarlama).
            Slider(value: Binding(get: { value.wrappedValue },
                                  set: { value.wrappedValue = ($0 / step).rounded() * step }),
                   in: range)
            Text(detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct DiagnosticsList: View {
    let entries: [DiagnosticEntry]

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    var body: some View {
        if entries.isEmpty {
            Text(T("Henüz kayıt yok. Bir pencereye tıkla.", "Nothing logged yet. Click a window."))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 10)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(entries) { entry in
                        HStack(spacing: 8) {
                            Image(systemName: symbol(entry.outcome))
                                .foregroundStyle(color(entry.outcome))
                                .frame(width: 16)
                            Text(Self.timeFormatter.string(from: entry.date))
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                            Text(entry.appName)
                                .lineLimit(1)
                                .frame(width: 130, alignment: .leading)
                            Text(describe(entry.outcome))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .font(.callout)
                        .padding(.vertical, 3)
                        Divider().opacity(0.5)
                    }
                }
            }
            .frame(height: 190)
        }
    }

    private func symbol(_ outcome: DiagnosticEntry.Outcome) -> String {
        switch outcome {
        case .activated: return "bolt.fill"
        case .timedOut: return "clock.badge.exclamationmark"
        case .passed: return "arrow.right"
        }
    }

    private func color(_ outcome: DiagnosticEntry.Outcome) -> Color {
        switch outcome {
        case .activated: return .green
        case .timedOut: return .orange
        case .passed: return .secondary
        }
    }

    private func describe(_ outcome: DiagnosticEntry.Outcome) -> String {
        switch outcome {
        case .activated(let ms, let path):
            return T("Etkinleştirildi, tıklama iletildi · \(String(format: "%.0f", ms)) ms · \(path.localizedName)",
                     "Activated, click delivered · \(String(format: "%.0f", ms)) ms · \(path.localizedName)")
        case .timedOut(let ms, let path):
            return T("Doğrulanamadı (\(String(format: "%.0f", ms)) ms, \(path.localizedName)) · tıklama yine de iletildi",
                     "Unconfirmed (\(String(format: "%.0f", ms)) ms, \(path.localizedName)) · click delivered anyway")
        case .passed(let reason):
            return T("Karışılmadı · ", "Left alone · ") + reason.localizedDescription
        }
    }
}

extension PassReason {
    var localizedDescription: String {
        switch self {
        case .disabled: return T("TekTık kapalı", "TekTık is off")
        case .paused: return T("duraklatılmış", "paused")
        case .buttonNotHandled: return T("bu fare tuşu kapsam dışı", "this mouse button is not handled")
        case .modifierBypass: return T("atlama tuşu basılıydı", "bypass key was held")
        case .noWindow: return T("imlecin altında pencere yok", "no window under the pointer")
        case .systemLayer: return T("sistem öğesi / yüzen panel", "system element / floating panel")
        case .appExcluded: return T("uygulama listesi gereği", "because of the app list")
        case .otherAppsOff: return T("başka uygulamalar kapsam dışı", "other apps not handled")
        case .sameAppOff: return T("aynı uygulama pencereleri kapsam dışı", "same-app windows not handled")
        case .alreadyKey: return T("pencere zaten etkin", "window already active")
        case .notStandardWindow: return T("standart pencere değil (sayfa, açılır pencere…)", "not a standard window (sheet, popover…)")
        case .accessibilityUnavailable: return T("uygulama Erişilebilirlik sorgusuna yanıt vermedi", "app did not answer the Accessibility query")
        case .systemBusy: return T("sistem kipi önde (Mission Control, kilit ekranı…)", "a system mode is in front (Mission Control, lock screen…)")
        case .notActivatable: return T("etkinleştirilemeyen arka plan süreci", "background process that cannot be activated")
        case .unfocusable: return T("pencere az önce etkinleştirilemedi; bir süre denenmeyecek", "window could not be activated a moment ago; backing off for a while")
        case .systemGesture: return T("⌥-tıklama (sistem hareketi: uygulamaya geç, şimdikini gizle)", "⌥-click (system gesture: switch app, hide the current one)")
        case .menuOpen: return T("bir menü açıktı; tıklama yalnızca menüyü kapatır", "a menu was open; the click only dismisses it")
        case .modalDialog: return T("uygulama bir iletişim kutusu bekliyor", "the app is waiting on a dialog")
        case .windowControl: return T("kapat / küçült düğmesi (macOS etkinleştirmeden çalıştırır)", "close / minimize button (macOS runs it without activating)")
        case .appBusy: return T("uygulama yavaş yanıt veriyor; tıklama bekletilmedi", "the app is slow to respond; the click was not held")
        case .unsupportedSystem: return T("bu macOS sürümünde pencere doğrulaması yapılamıyor", "window verification is unavailable on this macOS version")
        }
    }
}

extension FocusPath {
    var localizedName: String {
        switch self {
        case .fast: return T("hızlı yol", "fast path")
        case .assisted: return T("hızlı + destek", "fast + assist")
        case .compatible: return T("uyumlu yol", "compatible path")
        }
    }
}

// MARK: - Hakkında

struct AboutPane: View {
    var body: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 84, height: 84)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("TekTık").font(.system(size: 26, weight: .bold, design: .rounded))
                        Text(T("Sürüm \(Self.version)", "Version \(Self.version)")).foregroundStyle(.secondary)
                        Text(T("Tek tık yeter: pasif pencere hem öne gelir hem tıklaman işler.",
                               "One click is enough: the inactive window comes forward and your click acts."))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 6)
            }

            UpdateSection()

            Section {
                bullet("cursorarrow.motionlines", .orange,
                       T("İmleci gezdirmek hiçbir şeyi öne getirmez", "Hovering never raises anything"),
                       T("AutoRaise’in aksine TekTık imleç hareketine tepki vermez; pencere sen tıklayana kadar olduğu yerde kalır.",
                         "Unlike AutoRaise, TekTık ignores pointer movement; a window stays put until you click it."))
                bullet("cursorarrow.click.2", .blue,
                       T("Tıkladığın an: önce etkinleştir, sonra tıklamayı ilet", "On click: activate first, then deliver the click"),
                       T("Pasif bir pencereye bastığında TekTık tıklamayı birkaç milisaniye tutar, pencereyi etkin yapar ve aynı tıklamayı bırakır. Düğme, bağlantı ya da metin alanı ilk tıklamada tepki verir.",
                         "When you press on an inactive window, TekTık holds the click for a few milliseconds, makes the window active and releases that same click. The button, link or text field responds on the first click."))
                bullet("lock.shield.fill", .green,
                       T("Gizlilik", "Privacy"),
                       T("TekTık hiçbir veri toplamaz ve göndermez. Yalnızca fare tuşu basışlarının konumuna bakar; klavyeni dinlemez. Ağa tek bir nedenle bağlanır: yeni sürüm var mı diye GitHub’a bakmak ve onaylarsan o sürümü indirmek (yukarıdan kapatılabilir). Bu isteklerde yalnızca uygulamanın adı ve kurulu sürüm numarası gider.",
                         "TekTık collects and sends no data. It only looks at where mouse presses land; it does not listen to your keyboard. It connects to the network for one reason only: asking GitHub whether a newer version exists, and downloading it if you confirm (you can turn that off above). Those requests carry only the app’s name and installed version number."))
            } header: {
                Text(T("Nasıl çalışır", "How it works"))
            }
        }
        .formStyle(.grouped)
    }

    static var version: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        return build.map { "\(short) (\($0))" } ?? short
    }

    private func bullet(_ symbol: String, _ tint: Color, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                Text(text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
    }
}
