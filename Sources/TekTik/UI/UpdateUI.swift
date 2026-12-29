import AppKit
import Combine
import SwiftUI
import TekTikCore

// MARK: - Bildirim penceresi

/// "Yeni sürüm var, yüklemek ister misin?" diye soran küçük yüzen pencere.
///
/// Ekranın sağ üst köşesinde belirir; odağı ÇALMAZ (yazdığın uygulama etkin kalır) ve sen yanıtlayana
/// kadar kalır. Düğmeleri, TekTık etkin uygulama olmasa da ilk tıklamada çalışır.
@MainActor
final class UpdateBannerController {
    private let state: AppState
    private let updates: UpdateController
    private var panel: NSPanel?
    private var cancellables = Set<AnyCancellable>()

    var onShowDetails: (() -> Void)?

    init(state: AppState, updates: UpdateController) {
        self.state = state
        self.updates = updates
        // Gösterilecek bir şey kalmadığında (ör. denetim "güncelsin" dediğinde) kendiliğinden kapan;
        // içerik değiştikçe boyutu yeniden hesapla.
        updates.$phase
            .combineLatest(updates.$updatedFrom)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.contentChanged() }
            .store(in: &cancellables)
        // "Bu sürümü atla" dendiğinde soru yanıtlanmış olur: pencere kapanır.
        updates.$skippedVersion
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] skipped in
                guard let self, let skipped, case .available(let release) = self.updates.phase, release.version == skipped else { return }
                self.hide()
            }
            .store(in: &cancellables)
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    func show() {
        guard UpdateBannerView.hasContent(updates) else { return }
        if panel == nil {
            let root = UpdateBannerView(close: { [weak self] in self?.hide() },
                                        details: { [weak self] in self?.onShowDetails?() })
                .environmentObject(state)
                .environmentObject(updates)
            let hosting = FirstMouseHostingView(rootView: root)
            let created = BannerPanel(contentRect: NSRect(x: 0, y: 0, width: UpdateBannerView.width, height: 120),
                                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            created.isFloatingPanel = true
            created.level = .floating
            created.isOpaque = false
            created.backgroundColor = .clear
            created.hasShadow = true
            created.hidesOnDeactivate = false
            created.isMovableByWindowBackground = true
            created.isReleasedWhenClosed = false
            created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            created.contentView = hosting
            panel = created
        }
        layout(resetPosition: !(panel?.isVisible ?? false))
        panel?.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
    }

    private func contentChanged() {
        guard let panel, panel.isVisible else { return }
        if UpdateBannerView.hasContent(updates) {
            layout(resetPosition: false)
        } else {
            hide()
        }
    }

    /// Pencereyi içeriğin boyutuna getirir; üst kenarı sabit tutar (içerik aşağı doğru uzar).
    private func layout(resetPosition: Bool) {
        guard let panel, let view = panel.contentView else { return }
        view.layoutSubtreeIfNeeded()
        let size = NSSize(width: UpdateBannerView.width, height: max(80, view.fittingSize.height))
        var origin: NSPoint
        if resetPosition {
            let mouse = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens.first
            let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
            origin = NSPoint(x: visible.maxX - size.width - 16, y: visible.maxY - size.height - 12)
        } else {
            origin = NSPoint(x: panel.frame.minX, y: panel.frame.maxY - size.height)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    private final class BannerPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
}

struct UpdateBannerView: View {
    static let width: CGFloat = 400

    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var updates: UpdateController
    let close: () -> Void
    let details: () -> Void

    /// Bu durumda gösterilecek bir şey var mı?
    @MainActor
    static func hasContent(_ updates: UpdateController) -> Bool {
        switch updates.phase {
        case .available, .downloading, .installing, .restarting, .manual, .needsRestart, .stranded, .installFailed: return true
        case .idle, .checking, .upToDate, .checkFailed: return updates.updatedFrom != nil
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 42, height: 42)
            VStack(alignment: .leading, spacing: 6) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .frame(width: Self.width)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
        .environment(\.locale, L10n.locale)
        .id(state.settings.language)
    }

    @ViewBuilder
    private var content: some View {
        switch updates.phase {
        case .available(let release):
            title(T("TekTık \(release.version) hazır", "TekTık \(release.version) is available"))
            let mode = updates.installMode(for: release)
            switch mode {
            case .selfInstall:
                text(T("Sende \(current) kurulu. Şimdi yüklemek ister misin?", "You have \(current). Would you like to install it now?"))
            case .verifiedDownload, .pageOnly:
                text(T("Sende \(current) kurulu.", "You have \(current)."))
                if let problem = updates.selfInstallProblem { text(UpdateController.describe(problem)) }
            }
            HStack(spacing: 8) {
                switch mode {
                case .selfInstall:
                    Button(T("Yükle", "Install")) { updates.install() }
                        .buttonStyle(BannerPrimaryButtonStyle())
                case .verifiedDownload:
                    Button(T("İndir ve Doğrula", "Download and Verify")) { updates.install() }
                        .buttonStyle(BannerPrimaryButtonStyle())
                case .pageOnly:
                    Button(T("İndirme Sayfasını Aç", "Open Download Page")) {
                        updates.openReleasePage()
                        updates.postpone()
                        close()
                    }
                    .buttonStyle(BannerPrimaryButtonStyle())
                }
                Button(T("Daha Sonra", "Later")) {
                    updates.postpone()
                    close()
                }
                Spacer(minLength: 0)
                Button(T("Neler Yeni?", "What’s New?")) { details() }
                    .buttonStyle(.link)
            }
            .padding(.top, 2)

        case .downloading(let release, let fraction):
            title(T("TekTık \(release.version) indiriliyor…", "Downloading TekTık \(release.version)…"))
            ProgressView(value: fraction)
            HStack {
                Text(UpdateSection.percent(fraction)).monospacedDigit().font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button(T("Vazgeç", "Cancel")) { updates.cancelDownload() }
                    .controlSize(.small)
            }

        case .installing(let release):
            title(T("TekTık \(release.version) kuruluyor…", "Installing TekTık \(release.version)…"))
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                text(T("İmza doğrulanıyor ve yeni sürüm yerine konuyor.", "Verifying the signature and putting the new version in place."))
            }

        case .restarting(let release):
            title(T("TekTık \(release.version) kuruldu", "TekTık \(release.version) installed"))
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                text(T("Yeniden başlatılıyor…", "Restarting…"))
            }

        case .needsRestart(let release):
            title(T("TekTık \(release.version) kuruldu", "TekTık \(release.version) installed"))
            text(UpdateSection.needsRestartText)
            HStack(spacing: 8) {
                Button(T("TekTık’tan Çık", "Quit TekTık")) { updates.quitToFinishUpdate() }
                    .buttonStyle(BannerPrimaryButtonStyle())
                Spacer(minLength: 0)
                Button(T("Kapat", "Close")) { close() }
            }
            .padding(.top, 2)

        case .stranded:
            title(T("Güncelleme yarıda kaldı", "The update was interrupted"))
            text(UpdateSection.strandedText)
            HStack(spacing: 8) {
                Button(T("Finder’da Göster", "Show in Finder")) { updates.revealExported() }
                    .buttonStyle(BannerPrimaryButtonStyle())
                Spacer(minLength: 0)
                Button(T("Kapat", "Close")) { close() }
            }
            .padding(.top, 2)

        case .installFailed(let release, let failure):
            title(T("TekTık \(release.version) kurulamadı", "Could not install TekTık \(release.version)"))
            text(UpdateController.describe(failure))
            // Paketin kendisine güvenilemiyorsa kullanıcı aynı paketi elle indirmeye yönlendirilmez.
            if failure.isTrustFailure { text(UpdateController.trustWarning) }
            HStack(spacing: 8) {
                // Bu Mac'e uymayan sürüm yeniden denemekle kurulmaz.
                if !failure.isIncompatibility {
                    Button(T("Yeniden Dene", "Try Again")) { updates.retryInstall() }
                        .buttonStyle(BannerPrimaryButtonStyle())
                }
                if !failure.isTrustFailure {
                    Button(T("İndirme Sayfası", "Download Page")) { updates.openReleasePage() }
                }
                Spacer(minLength: 0)
                Button(T("Kapat", "Close")) { updates.resetToAvailable(); updates.postpone(); close() }
            }
            .padding(.top, 2)

        case .manual(let release, let exported, let reason):
            title(T("TekTık \(release.version): elle kurulum gerekiyor", "TekTık \(release.version): manual install needed"))
            text(UpdateController.describe(reason, exported: exported != nil))
            if let exported { text(UpdateSection.exportedText(exported)) }
            HStack(spacing: 8) {
                if exported != nil {
                    Button(T("Finder’da Göster", "Show in Finder")) { updates.revealExported() }
                        .buttonStyle(BannerPrimaryButtonStyle())
                } else {
                    Button(T("İndirme Sayfasını Aç", "Open Download Page")) { updates.openReleasePage() }
                        .buttonStyle(BannerPrimaryButtonStyle())
                }
                Spacer(minLength: 0)
                Button(T("Kapat", "Close")) { updates.postpone(); close() }
            }
            .padding(.top, 2)

        case .idle, .checking, .upToDate, .checkFailed:
            if let from = updates.updatedFrom {
                title(T("TekTık güncellendi", "TekTık was updated"))
                text(T("Sürüm \(current) kuruldu (önceki: \(from)).", "Version \(current) is installed (previously \(from))."))
                HStack {
                    Spacer(minLength: 0)
                    Button(T("Tamam", "OK")) { updates.acknowledgeUpdated(); close() }
                        .buttonStyle(BannerPrimaryButtonStyle())
                }
            }
        }
    }

    private var current: String { updates.currentVersion?.description ?? "?" }

    private func title(_ string: String) -> some View {
        Text(string).font(.headline).fixedSize(horizontal: false, vertical: true)
    }

    private func text(_ string: String) -> some View {
        Text(string).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// Bildirim penceresi hiçbir zaman "anahtar pencere" olmaz; sistemin belirgin düğme biçemi o durumda griye
/// döner. Asıl eylemin (Yükle) her zaman seçilebilmesi için dolgu rengi elle verilir.
private struct BannerPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.accentColor.opacity(configuration.isPressed ? 0.75 : 1)))
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

// MARK: - Ayarlar bölümü

/// Hakkında bölmesindeki "Güncellemeler" bölümü: durum, elle denetim, sürüm notları ve kurulum.
struct UpdateSection: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var updates: UpdateController

    var body: some View {
        Section {
            if !updates.isConfigured {
                Label(T("Bu derlemede güncelleme kaynağı tanımlı değil; yeni sürümler kendiliğinden bulunamaz.",
                        "No update source is configured in this build, so new versions cannot be found automatically."),
                      systemImage: "icloud.slash")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                statusRow
                detail
                Toggle(isOn: $state.settings.autoCheckUpdates) {
                    Text(T("Güncellemeleri kendiliğinden denetle", "Check for updates automatically"))
                    Text(T("Günde bir kez GitHub’daki sürümlere bakar; yenisi varsa yüklemek isteyip istemediğini sorar. Sen onaylamadan hiçbir şey kurulmaz.",
                           "Looks at the releases on GitHub once a day and asks whether to install a newer one. Nothing is installed without your say-so."))
                }
            }
        } header: {
            Text(T("Güncellemeler", "Updates"))
        } footer: {
            if let repository = updates.repository {
                Text(T("Kaynak: github.com/\(repository) — indirilen paket ancak bu TekTık’la aynı imzayı taşıyorsa kurulur.",
                       "Source: github.com/\(repository) — a downloaded package is installed only if it carries the same signature as this TekTık."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var statusRow: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(headline).font(.body.weight(.medium))
                if let line = subline {
                    Text(line).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            action
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var action: some View {
        switch updates.phase {
        case .idle, .upToDate, .checkFailed:
            Button(T("Şimdi Denetle", "Check Now")) { updates.checkNow() }
        case .checking, .installing, .restarting:
            ProgressView().controlSize(.small)
        case .available(let release):
            switch updates.installMode(for: release) {
            case .selfInstall:
                Button(T("Yükle ve Yeniden Başlat", "Install and Restart")) { updates.install() }
                    .buttonStyle(.borderedProminent)
            case .verifiedDownload:
                Button(T("İndir ve Doğrula", "Download and Verify")) { updates.install() }
                    .buttonStyle(.borderedProminent)
            case .pageOnly:
                Button(T("İndirme Sayfasını Aç", "Open Download Page")) { updates.openReleasePage() }
                    .buttonStyle(.borderedProminent)
            }
        case .downloading:
            Button(T("Vazgeç", "Cancel")) { updates.cancelDownload() }
        case .installFailed(_, let failure):
            if !failure.isIncompatibility {
                Button(T("Yeniden Dene", "Try Again")) { updates.retryInstall() }
            }
        case .manual(_, let exported, _):
            if exported != nil {
                Button(T("Finder’da Göster", "Show in Finder")) { updates.revealExported() }
            } else {
                Button(T("İndirme Sayfasını Aç", "Open Download Page")) { updates.openReleasePage() }
            }
        case .needsRestart:
            Button(T("TekTık’tan Çık", "Quit TekTık")) { updates.quitToFinishUpdate() }
                .buttonStyle(.borderedProminent)
        case .stranded:
            Button(T("Finder’da Göster", "Show in Finder")) { updates.revealExported() }
        }
    }

    /// Bu sürüm "atla" denmiş sürüm mü?
    private func isSkipped(_ release: ReleaseInfo) -> Bool {
        updates.skippedVersion == release.version
    }

    @ViewBuilder
    private var detail: some View {
        switch updates.phase {
        case .downloading(_, let fraction):
            ProgressView(value: fraction)
        case .available(let release), .installFailed(let release, _), .manual(let release, _, _):
            if !release.notes.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(T("Bu sürümde", "In this version")).font(.callout.weight(.medium))
                    ScrollView {
                        Text(release.notes)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 130)
                }
            }
            if case .installFailed(_, let failure) = updates.phase, failure.isTrustFailure {
                Label(UpdateController.trustWarning, systemImage: "exclamationmark.shield")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 14) {
                // Paketin kendisine güvenilemediyse aynı sürümün sayfasına yönlendirme yapılmaz.
                if !isTrustFailure {
                    Button(T("Sürüm Sayfası", "Release Page")) { updates.openReleasePage() }
                        .buttonStyle(.link)
                }
                // Sürüm kaydı bayatlamış olabilir (paket yeniden yüklendi, sürüm geri çekildi, yenisi çıktı).
                Button(T("Yeniden Denetle", "Check Again")) { updates.checkNow() }
                    .buttonStyle(.link)
                Spacer()
                if case .available = updates.phase {
                    if isSkipped(release) {
                        Button(T("Atlamayı Geri Al", "Undo Skip")) { updates.undoSkip() }
                            .controlSize(.small)
                    } else {
                        Button(T("Bu Sürümü Atla", "Skip This Version")) { updates.skip() }
                            .controlSize(.small)
                    }
                }
            }
            if let failure = updates.lastCheckFailure {
                Label(T("Yeniden denetlenemedi; eldeki bilgi gösteriliyor. ", "Could not check again; showing what is already known. ")
                      + UpdateController.describe(failure), systemImage: "wifi.exclamationmark")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if case .available = updates.phase, updates.installMode(for: release) != .selfInstall,
               let problem = updates.selfInstallProblem {
                Label(UpdateController.describe(problem), systemImage: "hand.raised")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        default:
            EmptyView()
        }
    }

    private var isTrustFailure: Bool {
        if case .installFailed(_, let failure) = updates.phase { return failure.isTrustFailure }
        return false
    }

    // MARK: Banner ile ortak metinler

    /// Dil yüzde işaretinin yerini belirler: "%42" / "42%".
    static func percent(_ fraction: Double) -> String {
        let value = Int((fraction * 100).rounded())
        return T("%\(value)", "\(value)%")
    }

    static var needsRestartText: String {
        T("Yeni sürüm yerinde ama TekTık kendini yeniden başlatamadı. TekTık’tan çık ve yeniden aç.",
          "The new version is in place but TekTık could not restart itself. Quit TekTık and open it again.")
    }

    static var strandedText: String {
        T("TekTık eski yerine geri konamadı. Çalışan kopya silinmedi; Finder’da gösterilen klasörde duruyor. Onu Uygulamalar klasörüne geri sürükle.",
          "TekTık could not be put back in its place. The working copy was not deleted; it is in the folder shown in Finder. Drag it back into Applications.")
    }

    static func exportedText(_ exported: URL) -> String {
        UpdateController.isInDownloads(exported)
            ? T("Doğrulanmış yeni sürüm İndirilenler klasöründe. TekTık’tan çık, onu Uygulamalar klasörüne sürükle ve yeniden aç.",
                "The verified new version is in your Downloads folder. Quit TekTık, drag it into Applications and open it again.")
            : T("Doğrulanmış yeni sürüm İndirilenler’e konamadı; geçici bir klasörde duruyor (Finder’da gösterilir). TekTık’tan çık, onu Uygulamalar klasörüne sürükle ve yeniden aç.",
                "The verified new version could not be put in Downloads; it is in a temporary folder (shown in Finder). Quit TekTık, drag it into Applications and open it again.")
    }

    private var current: String { updates.currentVersion?.description ?? "?" }

    private var headline: String {
        switch updates.phase {
        case .idle: return T("Sürüm \(current) kurulu", "Version \(current) is installed")
        case .checking: return T("Denetleniyor…", "Checking…")
        case .upToDate: return T("TekTık güncel", "TekTık is up to date")
        case .available(let release):
            return isSkipped(release)
                ? T("TekTık \(release.version) hazır (atlandı)", "TekTık \(release.version) is available (skipped)")
                : T("TekTık \(release.version) hazır", "TekTık \(release.version) is available")
        case .downloading(let release, let fraction):
            return T("TekTık \(release.version) indiriliyor… \(Self.percent(fraction))",
                     "Downloading TekTık \(release.version)… \(Self.percent(fraction))")
        case .installing(let release): return T("TekTık \(release.version) kuruluyor…", "Installing TekTık \(release.version)…")
        case .restarting: return T("Kuruldu, yeniden başlatılıyor…", "Installed, restarting…")
        case .manual(let release, _, _): return T("TekTık \(release.version): elle kurulum gerekiyor", "TekTık \(release.version): manual install needed")
        case .checkFailed: return T("Denetlenemedi", "Could not check")
        case .needsRestart(let release): return T("TekTık \(release.version) kuruldu", "TekTık \(release.version) installed")
        case .stranded: return T("Güncelleme yarıda kaldı", "The update was interrupted")
        case .installFailed(let release, _): return T("TekTık \(release.version) kurulamadı", "Could not install TekTık \(release.version)")
        }
    }

    private var subline: String? {
        switch updates.phase {
        case .idle, .upToDate:
            guard let date = updates.lastChecked else { return T("Henüz denetlenmedi.", "Not checked yet.") }
            let formatter = DateFormatter()
            formatter.locale = L10n.locale
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            return T("Sürüm \(current) · son denetim: \(formatter.string(from: date))",
                     "Version \(current) · last checked: \(formatter.string(from: date))")
        case .available(let release):
            return isSkipped(release)
                ? T("Sende \(current) kurulu. Bu sürüm için bildirim gösterilmeyecek; bir sonraki sürümde yeniden haber verilir.",
                    "You have \(current). You will not be asked about this version again; the next one will be announced.")
                : T("Sende \(current) kurulu.", "You have \(current).")
        case .checkFailed(let failure): return UpdateController.describe(failure)
        case .installFailed(_, let failure): return UpdateController.describe(failure)
        case .manual(_, let exported, let reason):
            let text = UpdateController.describe(reason, exported: exported != nil)
            return exported.map { text + " " + Self.exportedText($0) } ?? text
        case .needsRestart: return Self.needsRestartText
        case .stranded: return Self.strandedText
        case .checking, .downloading, .installing, .restarting: return nil
        }
    }

    private var symbol: String {
        switch updates.phase {
        case .idle, .checking: return "arrow.triangle.2.circlepath"
        case .upToDate: return "checkmark.seal.fill"
        case .available, .downloading, .installing, .restarting: return "arrow.down.circle.fill"
        case .needsRestart: return "checkmark.circle.fill"
        case .manual: return "hand.raised.fill"
        case .checkFailed, .installFailed, .stranded: return "exclamationmark.triangle.fill"
        }
    }

    private var tint: Color {
        switch updates.phase {
        case .idle, .checking: return .secondary
        case .upToDate: return .green
        case .available, .downloading, .installing, .restarting, .needsRestart: return .accentColor
        case .manual, .checkFailed, .installFailed, .stranded: return .orange
        }
    }
}
