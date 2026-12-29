import AppKit
import SwiftUI
import TekTikCore

enum SettingsPane: String, CaseIterable, Identifiable, Hashable {
    case general, behavior, apps, feedback, lab, stats, advanced, about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return T("Genel", "General")
        case .behavior: return T("Davranış", "Behaviour")
        case .apps: return T("Uygulamalar", "Apps")
        case .feedback: return T("Görsel Geri Bildirim", "Visual Feedback")
        case .lab: return T("Deneme Alanı", "Test Lab")
        case .stats: return T("İstatistikler", "Statistics")
        case .advanced: return T("Gelişmiş", "Advanced")
        case .about: return T("Hakkında", "About")
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .behavior: return "cursorarrow.click.2"
        case .apps: return "square.stack.3d.up.fill"
        case .feedback: return "circle.dotted.circle"
        case .lab: return "testtube.2"
        case .stats: return "chart.bar.fill"
        case .advanced: return "wrench.and.screwdriver.fill"
        case .about: return "info.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .general: return .gray
        case .behavior: return .blue
        case .apps: return .indigo
        case .feedback: return .pink
        case .lab: return .teal
        case .stats: return .green
        case .advanced: return .orange
        case .about: return .cyan
        }
    }
}

@MainActor
final class SettingsNavigation: ObservableObject {
    @Published var pane: SettingsPane = .general
}

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let state: AppState
    private let navigation = SettingsNavigation()
    private var window: NSWindow?

    init(state: AppState) {
        self.state = state
    }

    func show(pane: SettingsPane? = nil) {
        if let pane { navigation.pane = pane }
        if window == nil {
            let root = SettingsRootView()
                .environmentObject(state)
                .environmentObject(state.updates)
                .environmentObject(navigation)
            let hosting = NSHostingController(rootView: root)
            let w = NSWindow(contentViewController: hosting)
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.title = "TekTık"
            w.setContentSize(NSSize(width: 820, height: 580))
            w.contentMinSize = NSSize(width: 760, height: 520)
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            w.setFrameAutosaveName("TekTikSettingsWindow")
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    var isVisible: Bool { window?.isVisible ?? false }
}

struct SettingsRootView: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var navigation: SettingsNavigation

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 760, minHeight: 520)
        .environment(\.locale, L10n.locale)
        // Dil değişince tüm metinlerin yeniden kurulması için kimliği dile bağla.
        .id(state.settings.language)
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            List(selection: Binding<SettingsPane?>(
                get: { navigation.pane },
                set: { if let new = $0 { navigation.pane = new } }
            )) {
                ForEach(SettingsPane.allCases) { pane in
                    SidebarRow(pane: pane).tag(pane)
                }
            }
            .listStyle(.sidebar)

            Divider()
            SidebarStatus()
                .padding(12)
        }
        .frame(width: 216)
    }

    @ViewBuilder
    private var detail: some View {
        switch navigation.pane {
        case .general: GeneralPane()
        case .behavior: BehaviorPane()
        case .apps: AppsPane()
        case .feedback: FeedbackPane()
        case .lab: LabPane()
        case .stats: StatsPane()
        case .advanced: AdvancedPane()
        case .about: AboutPane()
        }
    }
}

private struct SidebarRow: View {
    let pane: SettingsPane

    var body: some View {
        Label {
            Text(pane.title)
        } icon: {
            Image(systemName: pane.symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(pane.tint.gradient))
        }
        .padding(.vertical, 2)
    }
}

/// Kenar çubuğunun altındaki küçük durum göstergesi + ana anahtar.
private struct SidebarStatus: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        HStack(spacing: 8) {
            StatusDot(status: state.status)
            Text(shortTitle)
                .font(.callout)
                .lineLimit(1)
            Spacer(minLength: 4)
            Toggle("", isOn: $state.settings.enabled)
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
                .help(T("TekTık’ı aç/kapat", "Turn TekTık on or off"))
        }
    }

    private var shortTitle: String {
        switch state.status {
        case .active: return T("Çalışıyor", "Running")
        case .paused: return T("Duraklatıldı", "Paused")
        case .disabled: return T("Kapalı", "Off")
        case .needsPermission, .limitedPermission: return T("İzin gerekli", "Needs permission")
        case .engineFailed: return T("Yeniden başlat", "Needs restart")
        case .unsupported: return T("Desteklenmiyor", "Unsupported")
        }
    }
}

struct StatusDot: View {
    let status: AppState.Status

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 9, height: 9)
            .overlay(Circle().stroke(color.opacity(0.35), lineWidth: 3))
    }

    private var color: Color {
        switch status {
        case .active: return .green
        case .paused: return .orange
        case .disabled: return .gray
        case .needsPermission, .unsupported: return .red
        case .limitedPermission, .engineFailed: return .orange
        }
    }
}

/// Genel bölmesinin üstündeki büyük durum kartı.
struct StatusCard: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                Circle().fill(tint.opacity(0.16))
                Image(systemName: symbol)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(tint)
            }
            .frame(width: 46, height: 46)

            VStack(alignment: .leading, spacing: 3) {
                Text(state.statusTitle).font(.headline)
                Text(state.statusDetail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            action
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var action: some View {
        switch state.status {
        case .needsPermission, .limitedPermission:
            Button(T("İzin Ver…", "Grant Access…")) { state.requestAccessibility() }
                .buttonStyle(.borderedProminent)
        case .engineFailed:
            Button(T("Yeniden Başlat", "Restart")) { state.relaunch() }
                .buttonStyle(.borderedProminent)
        case .paused:
            Button(T("Sürdür", "Resume")) { state.resume() }
        case .active, .disabled, .unsupported:
            EmptyView()
        }
    }

    private var tint: Color {
        switch state.status {
        case .active: return .green
        case .paused: return .orange
        case .disabled: return .gray
        case .needsPermission, .unsupported: return .red
        case .limitedPermission, .engineFailed: return .orange
        }
    }

    private var symbol: String {
        switch state.status {
        case .active: return "cursorarrow.click.2"
        case .paused: return "pause.fill"
        case .disabled: return "power"
        case .needsPermission, .limitedPermission: return "lock.fill"
        case .engineFailed, .unsupported: return "exclamationmark.triangle.fill"
        }
    }
}

/// Bölme başlığı + açıklama; her bölmenin en üstünde aynı düzeni verir.
struct PaneHeader: View {
    let pane: SettingsPane
    let subtitle: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: pane.symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(pane.tint.gradient))
            VStack(alignment: .leading, spacing: 2) {
                Text(pane.title).font(.title3.weight(.semibold))
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }
}

/// Bir uygulamanın simgesi (paket kimliğinden).
struct AppIconView: View {
    let bundleID: String
    var size: CGFloat = 22

    var body: some View {
        Image(nsImage: Self.icon(for: bundleID))
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
    }

    static func icon(for bundleID: String) -> NSImage {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil) ?? NSImage()
    }
}
