import AppKit
import SwiftUI
import TekTikCore

@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private let state: AppState
    private var window: NSWindow?
    var onFinish: (() -> Void)?

    init(state: AppState) {
        self.state = state
    }

    func show() {
        if window == nil {
            let root = OnboardingView(finish: { [weak self] in self?.finish() })
                .environmentObject(state)
            let hosting = NSHostingController(rootView: root)
            let w = NSWindow(contentViewController: hosting)
            w.styleMask = [.titled, .closable, .fullSizeContentView]
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.setContentSize(NSSize(width: 580, height: 700))
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    var isVisible: Bool { window?.isVisible ?? false }

    private func finish() {
        state.settings.hasCompletedOnboarding = true
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        state.settings.hasCompletedOnboarding = true
        onFinish?()
    }
}

struct OnboardingView: View {
    @EnvironmentObject private var state: AppState
    let finish: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 88, height: 88)
                Text(T("TekTık’a hoş geldin", "Welcome to TekTık"))
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                Text(T("Pasif pencereye bir kez tıkla: pencere öne gelsin, tıklaman da işlesin.",
                       "Click an inactive window once: it comes forward and your click acts."))
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 34)
            .padding(.horizontal, 36)

            ComparisonDiagram()
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 28)
                .padding(.top, 22)

            permissionCard
                .padding(.horizontal, 28)
                .padding(.top, 18)

            Spacer(minLength: 12)

            HStack {
                Toggle(T("Oturum açılışında başlat", "Launch at login"),
                       isOn: Binding(get: { state.loginItemEnabled }, set: { state.setLoginItem($0) }))
                    .disabled(!LoginItem.isAvailable)
                Spacer()
                Button(state.accessibilityGranted ? T("Başla", "Get Started") : T("Şimdilik Geç", "Skip for Now"),
                       action: finish)
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.large)
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 24)
        }
        .frame(width: 580, height: 700)
        .environment(\.locale, L10n.locale)
    }

    private var permissionCard: some View {
        let granted = state.accessibilityGranted
        let failed = state.status == .engineFailed
        let unsupported = state.status == .unsupported
        let running = state.status == .active
        let tint: Color = granted
            ? (unsupported ? .red : (failed ? .orange : (running ? .green : .secondary)))
            : .orange
        return HStack(alignment: .top, spacing: 14) {
            Image(systemName: granted
                  ? (unsupported ? "exclamationmark.triangle.fill"
                     : (failed ? "arrow.clockwise.circle.fill" : (running ? "checkmark.shield.fill" : "pause.circle.fill")))
                  : "hand.raised.fill")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 34)
            VStack(alignment: .leading, spacing: 7) {
                Text(cardTitle).font(.headline)
                if granted {
                    Text(unsupported
                         ? state.statusDetail
                         : failed
                         ? T("İzin verildi; etkinleşmesi için TekTık’ın bir kez yeniden başlatılması gerekiyor.",
                             "Access granted; TekTık needs one restart for it to take effect.")
                         : running
                         ? T("TekTık çalışıyor. Menü çubuğundaki simgeden ayarlara ve Deneme Alanı’na ulaşabilirsin.",
                             "TekTık is running. Use the menu bar icon to reach settings and the Test Lab.")
                         : state.statusTitle + ". " + state.statusDetail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if failed {
                        Button(T("TekTık’ı Yeniden Başlat", "Restart TekTık")) { state.relaunch() }
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    Text(state.trust == .limited
                         ? T("Şu an yalnızca seçili uygulamalar için izin var. TekTık’ın her pencerede çalışabilmesi için tam izin gerekli:",
                             "Access is currently limited to chosen apps. TekTık needs full access to work in every window:")
                         : T("TekTık’ın tıklamayı görüp pencereyi etkinleştirebilmesi için macOS bu izni şart koşuyor:",
                             "macOS requires this access so TekTık can see the click and activate the window:"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(Array(Permissions.steps.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(index + 1)")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(width: 16, height: 16)
                                .background(Circle().fill(Color.orange))
                            Text(step)
                                .font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    HStack(spacing: 10) {
                        Button(T("Sistem Ayarlarını Aç", "Open System Settings")) { state.requestAccessibility() }
                            .buttonStyle(.borderedProminent)
                        ProgressView().controlSize(.small)
                        Text(T("İzin bekleniyor…", "Waiting for access…"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(tint.opacity(0.35)))
        .animation(.default, value: state.trust)
    }

    private var cardTitle: String {
        switch state.trust {
        case .full: return T("İzin verildi", "Access granted")
        case .limited: return T("Bir adım daha: tam izin", "One more step: full access")
        case .none: return T("Tek adım kaldı: \(Permissions.shortName.lowercased(with: L10n.locale))",
                             "One step left: \(Permissions.shortName.lowercased())")
        }
    }
}

/// "macOS'te iki tık — TekTık ile tek tık" karşılaştırması.
private struct ComparisonDiagram: View {
    var body: some View {
        HStack(spacing: 12) {
            column(title: T("Normalde", "Normally"),
                   tint: .secondary,
                   steps: [
                    ("1", T("1. tık pencereyi etkinleştirir", "1st click activates the window")),
                    ("2", T("2. tık düğmeye basar", "2nd click presses the button")),
                   ],
                   footer: T("2 tıklama", "2 clicks"))
            Image(systemName: "arrow.right")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.tertiary)
            column(title: T("TekTık ile", "With TekTık"),
                   tint: .accentColor,
                   steps: [
                    ("1", T("Tek tık: pencere etkinleşir ve düğmeye basılır", "One click: window activates and the button is pressed")),
                   ],
                   footer: T("1 tıklama", "1 click"))
        }
    }

    private func column(title: String, tint: Color, steps: [(String, String)], footer: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(tint)
            ForEach(steps, id: \.0) { step in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "cursorarrow.click")
                        .foregroundStyle(tint)
                    Text(step.1)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            Text(footer)
                .font(.system(.title3, design: .rounded).weight(.bold))
                .foregroundStyle(tint)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 124, maxHeight: 124, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.05)))
    }
}
