import Foundation
import CoreGraphics

/// Ekrandaki bir pencerenin, karar vermek için gereken en küçük özeti.
/// Koordinatlar CoreGraphics genel uzayındadır (sol üst köşe başlangıç).
public struct WindowSnapshot: Equatable, Sendable {
    public let id: UInt32
    public let pid: Int32
    public let layer: Int
    public let bounds: CGRect
    public let alpha: Double
    public let ownerName: String?

    public init(id: UInt32, pid: Int32, layer: Int, bounds: CGRect, alpha: Double = 1, ownerName: String? = nil) {
        self.id = id
        self.pid = pid
        self.layer = layer
        self.bounds = bounds
        self.alpha = alpha
        self.ownerName = ownerName
    }

    /// Fare olaylarını alabilecek, görünür bir pencere mi?
    public var isVisible: Bool {
        alpha > 0.01 && bounds.width >= 1 && bounds.height >= 1
    }
}

/// Pencere yığını üzerinde, süreçler arası çağrı gerektirmeyen saf sorgular.
/// `windows` her yerde önden arkaya sıralıdır (CGWindowListCopyWindowInfo'nun verdiği sıra).
public enum WindowStack {
    /// NSPopUpMenuWindowLevel: açık menüler (bağlam menüsü, menü çubuğu menüsü, açılır düğme menüsü).
    public static let popUpMenuLayer = 101
    /// NSModalPanelWindowLevel: uygulamayı kilitleyen iletişim kutuları.
    public static let modalPanelLayer = 8

    /// Ekranda açık bir menü var mı? `persistent` içindekiler (sürekli duran katman pencereleri) sayılmaz.
    public static func openMenu(in windows: [WindowSnapshot], ignoring ignored: Set<UInt32>,
                                persistent: Set<UInt32> = []) -> WindowSnapshot? {
        windows.first { $0.layer == popUpMenuLayer && $0.isVisible && !ignored.contains($0.id) && !persistent.contains($0.id) }
    }

    /// Verilen sürecin kilitleyici (modal) düzeyde bir penceresi var mı?
    public static func modalPanel(of pid: Int32, in windows: [WindowSnapshot], excluding target: UInt32) -> WindowSnapshot? {
        windows.first { $0.pid == pid && $0.layer == modalPanelLayer && $0.isVisible && $0.id != target }
    }

    /// Normal düzeydeki (katman 0) en öndeki görünür pencere.
    public static func topNormalWindow(in windows: [WindowSnapshot], ignoring ignored: Set<UInt32>) -> WindowSnapshot? {
        windows.first { $0.layer == 0 && $0.isVisible && !ignored.contains($0.id) }
    }

    /// Hedefin önündeki (kesişsin kesişmesin) normal düzeydeki görünür pencereler. Hedef listede yoksa nil.
    public static func windowsAbove(_ target: UInt32, in windows: [WindowSnapshot],
                                    ignoring ignored: Set<UInt32>) -> [WindowSnapshot]? {
        guard let index = windows.firstIndex(where: { $0.id == target }) else { return nil }
        return windows[..<index].filter { $0.layer == 0 && $0.isVisible && !ignored.contains($0.id) }
    }

    /// Hedefin önünde durup onunla kesişen normal düzeydeki pencereler. Hedef listede yoksa nil.
    public static func obstructors(of target: UInt32, in windows: [WindowSnapshot],
                                   ignoring ignored: Set<UInt32>) -> [WindowSnapshot]? {
        guard let index = windows.firstIndex(where: { $0.id == target }) else { return nil }
        let bounds = windows[index].bounds
        return windows[..<index].filter {
            $0.layer == 0 && $0.isVisible && !ignored.contains($0.id) && $0.bounds.intersects(bounds)
        }
    }
}

public enum HitTester {
    /// İmleç penceresi ve benzeri WindowServer süslemeleri bu düzeyin üzerinde yaşar;
    /// tıklamayı asla onlar almaz, bu yüzden isabet testinde yok sayılır.
    public static let decorationLayerFloor = 2_000_000_000

    /// `windows` önden arkaya sıralı olmalıdır (CGWindowListCopyWindowInfo'nun verdiği sıra).
    public static func topWindow(at point: CGPoint,
                                 in windows: [WindowSnapshot],
                                 ignoring ignored: Set<UInt32> = []) -> WindowSnapshot? {
        for w in windows {
            if ignored.contains(w.id) { continue }
            if w.layer >= decorationLayerFloor { continue }
            if !w.isVisible { continue }
            if w.bounds.contains(point) { return w }
        }
        return nil
    }
}

public enum MouseButton: Sendable, Equatable {
    case left, right, other
}

public struct ModifierSet: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let command = ModifierSet(rawValue: 1 << 0)
    public static let option = ModifierSet(rawValue: 1 << 1)
    public static let control = ModifierSet(rawValue: 1 << 2)
    public static let shift = ModifierSet(rawValue: 1 << 3)
    public static let function = ModifierSet(rawValue: 1 << 4)

    public func contains(_ bypass: BypassModifier) -> Bool {
        switch bypass {
        case .none: return false
        case .command: return contains(ModifierSet.command)
        case .option: return contains(ModifierSet.option)
        case .control: return contains(ModifierSet.control)
        case .shift: return contains(ModifierSet.shift)
        case .function: return contains(ModifierSet.function)
        }
    }
}

/// Bir tıklamaya neden karışılmadığı. Tanılama günlüğünde gösterilir.
public enum PassReason: String, Sendable, CaseIterable {
    case disabled
    case paused
    case buttonNotHandled
    case modifierBypass
    case noWindow
    case systemLayer
    case appExcluded
    case otherAppsOff
    case sameAppOff
    case alreadyKey
    case notStandardWindow
    case accessibilityUnavailable
    /// Mission Control, kilit ekranı, parola penceresi gibi bir sistem kipi önde.
    case systemBusy
    /// Hedef süreç etkinleştirilemeyen bir arka plan sürecine ait.
    case notActivatable
    /// Bu pencere daha önce etkinleştirilmeye çalışıldı ve anahtar pencere olmadı.
    case unfocusable
    /// ⌥-tıklama: macOS'in "tıklanan uygulamaya geç, şimdikini gizle" hareketi.
    case systemGesture
    /// Bir menü açık: dışarıya tıklamak yalnızca menüyü kapatır.
    case menuOpen
    /// Hedef uygulama kilitleyici bir iletişim kutusu gösteriyor.
    case modalDialog
    /// Arka plandaki pencerenin kapat / küçült düğmesi: macOS bunu uygulamayı etkinleştirmeden yapar.
    case windowControl
    /// Uygulama Erişilebilirlik sorgularına çok yavaş yanıt veriyor; tıklama bekletilmedi.
    case appBusy
    /// Bu macOS sürümünde pencere doğrulaması için gereken sistem çağrısı yok.
    case unsupportedSystem
}

public enum CandidateKind: Sendable, Equatable {
    /// Tıklanan pencere, öndeki uygulamadan farklı bir uygulamaya ait.
    case otherApp
    /// Tıklanan pencere öndeki uygulamaya ait; anahtar pencere olup olmadığı ayrıca sorulmalı.
    case sameApp
}

public enum ClickVerdict: Equatable, Sendable {
    case pass(PassReason)
    case candidate(WindowSnapshot, CandidateKind)
}

public struct ClickInput: Sendable {
    public var settings: Settings
    public var now: Date
    public var button: MouseButton
    public var modifiers: ModifierSet
    public var hit: WindowSnapshot?
    public var frontmostPID: Int32?
    /// Öndeki uygulamanın paket kimliği (bilinmiyorsa nil).
    public var frontmostBundleID: String?
    /// Tıklanan pencerenin sahibi uygulamanın paket kimliği (bilinmiyorsa nil).
    public var targetBundleID: String?
    /// Hedef süreç kullanıcı tarafından etkinleştirilebilen bir uygulama mı?
    public var targetIsActivatable: Bool

    public init(settings: Settings, now: Date, button: MouseButton, modifiers: ModifierSet,
                hit: WindowSnapshot?, frontmostPID: Int32?, frontmostBundleID: String? = nil,
                targetBundleID: String?, targetIsActivatable: Bool = true) {
        self.settings = settings
        self.now = now
        self.button = button
        self.modifiers = modifiers
        self.hit = hit
        self.frontmostPID = frontmostPID
        self.frontmostBundleID = frontmostBundleID
        self.targetBundleID = targetBundleID
        self.targetIsActivatable = targetIsActivatable
    }
}

public enum DecisionEngine {
    /// Bu süreçler öndeyken (Mission Control, kilit ekranı, parola istemi…) hiçbir tıklamaya karışılmaz.
    public static let busyFrontmostBundleIDs: Set<String> = [
        "com.apple.dock",
        "com.apple.windowmanager",
        "com.apple.loginwindow",
        "com.apple.screensaver.engine",
        "com.apple.securityagent",
        "com.apple.screencaptureui",
    ]

    /// Pencereleri "normal" düzeyde görünse bile asla etkinleştirilmeye çalışılmayan sistem süreçleri.
    public static let untouchableTargetBundleIDs: Set<String> = [
        "com.apple.dock",
        "com.apple.windowmanager",
        "com.apple.loginwindow",
        "com.apple.screensaver.engine",
        "com.apple.securityagent",
        "com.apple.screencaptureui",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.systemuiserver",
        "com.apple.spotlight",
    ]

    /// AppKit, ⌃ basılı sol tıklamayı sağ tıklama (bağlam menüsü) olarak yorumlar.
    public static func effectiveButton(_ button: MouseButton, modifiers: ModifierSet) -> MouseButton {
        button == .left && modifiers.contains(ModifierSet.control) ? .right : button
    }

    /// Ucuz ön eleme: hiçbir süreçler arası çağrı gerektirmeyen her şeye burada karar verilir.
    /// `.candidate` dönerse motor, gerekirse Erişilebilirlik sorgusuyla son kararı verir.
    public static func evaluate(_ input: ClickInput) -> ClickVerdict {
        let s = input.settings
        guard s.enabled else { return .pass(.disabled) }
        if s.isPaused(at: input.now) { return .pass(.paused) }

        switch effectiveButton(input.button, modifiers: input.modifiers) {
        case .left: break
        case .right: if !s.handleRightClick { return .pass(.buttonNotHandled) }
        case .other: if !s.handleMiddleClick { return .pass(.buttonNotHandled) }
        }

        if input.modifiers.contains(s.bypassModifier) { return .pass(.modifierBypass) }

        if let front = input.frontmostBundleID?.lowercased(), busyFrontmostBundleIDs.contains(front) {
            return .pass(.systemBusy)
        }

        guard let hit = input.hit else { return .pass(.noWindow) }
        // Menü çubuğu, Dock, açılır menüler, bildirimler, yüzen paneller… (normal pencere düzeyi = 0)
        guard hit.layer == 0 else { return .pass(.systemLayer) }

        if let target = input.targetBundleID?.lowercased(), untouchableTargetBundleIDs.contains(target) {
            return .pass(.systemLayer)
        }
        guard input.targetIsActivatable else { return .pass(.notActivatable) }
        guard s.isAppAllowed(bundleID: input.targetBundleID) else { return .pass(.appExcluded) }

        if let front = input.frontmostPID, front == hit.pid {
            guard s.handleSameAppWindows else { return .pass(.sameAppOff) }
            return .candidate(hit, .sameApp)
        }
        guard s.handleOtherApps else { return .pass(.otherAppsOff) }
        // ⌥-tıklama başka bir uygulamanın penceresinde sistem hareketidir (o uygulamaya geç, şimdikini gizle).
        // Önceden etkinleştirirsek hareket tetiklenmez ve tıklama içeriğe gider; bu yüzden karışma.
        if input.button == .left, input.modifiers.contains(ModifierSet.option),
           !input.modifiers.contains(ModifierSet.control) {
            return .pass(.systemGesture)
        }
        return .candidate(hit, .otherApp)
    }
}
