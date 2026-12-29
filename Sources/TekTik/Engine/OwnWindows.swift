import AppKit

/// TekTık'ın KENDİ pencerelerinin durumu ve onları etkinleştirme istekleri.
///
/// Olay musluğu kendi iş parçacığında çalışır; AppKit'e (ve kendi sürecimize yönelen Erişilebilirlik
/// çağrılarına) yalnızca ana iş parçacığından dokunulabilir. Bu sınıf aradaki köprüdür:
///  * ana iş parçacığı, bildirimler geldikçe küçük bir durum özetini kilitli kutuya yazar,
///  * musluk iş parçacığı yalnızca o özeti okur,
///  * etkinleştirme istekleri ana kuyruğa gönderilir.
/// Tıklama tutulurken ana iş parçacığı serbesttir (bekleyen musluk iş parçacığıdır), bu yüzden kilitlenme olmaz.
final class OwnWindows: @unchecked Sendable {
    struct Snapshot {
        fileprivate var active = false
        /// Anahtar pencere ve (anahtar pencere bir sayfaysa) sayfanın bağlı olduğu pencere.
        fileprivate var keys: Set<UInt32> = []
        fileprivate var modal = false
        fileprivate var rejected: Set<UInt32> = []
        /// Görünür pencerelerin kapat / küçült düğmeleri (CoreGraphics genel uzayı).
        fileprivate var controlFrames: [CGRect] = []

        func isKey(_ windowID: UInt32) -> Bool { active && keys.contains(windowID) }
        func isRejected(_ windowID: UInt32) -> Bool { rejected.contains(windowID) }
        /// Kilitleyici bir iletişim kutusu (dosya seçici, uyarı) açık mı?
        var isModal: Bool { modal }
        func isWindowControl(at point: CGPoint) -> Bool { controlFrames.contains { $0.contains(point) } }
    }

    private let state = Atomic(Snapshot())
    private var observers: [NSObjectProtocol] = []

    var snapshot: Snapshot { state.value }

    // MARK: Ana iş parçacığı

    @MainActor
    func startObserving() {
        guard observers.isEmpty else { return }
        let names: [Notification.Name] = [
            NSApplication.didBecomeActiveNotification,
            NSApplication.didResignActiveNotification,
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification,
            NSWindow.didBecomeMainNotification,
            NSWindow.didMoveNotification,
            NSWindow.didResizeNotification,
            NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification,
            NSWindow.willCloseNotification,
        ]
        for name in names {
            let token = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
                // "Kapanacak" bildirimi pencere hâlâ açıkken gelir; kapandıktan sonra bir kez daha bak.
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.refresh() } }
            }
            observers.append(token)
        }
        refresh()
    }

    @MainActor
    func refresh() {
        let app = NSApplication.shared
        let active = app.isActive
        var keys = Set<UInt32>()
        if active, let key = app.keyWindow {
            keys.insert(UInt32(truncatingIfNeeded: key.windowNumber))
            if let parent = key.sheetParent { keys.insert(UInt32(truncatingIfNeeded: parent.windowNumber)) }
        }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        var frames: [CGRect] = []
        for window in app.windows where window.isVisible {
            for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton] {
                guard let button = window.standardWindowButton(kind), !button.isHidden else { continue }
                let onScreen = window.convertToScreen(button.convert(button.bounds, to: nil))
                frames.append(CGRect(x: onScreen.minX, y: primaryHeight - onScreen.maxY,
                                     width: onScreen.width, height: onScreen.height))
            }
        }
        let modal = app.modalWindow != nil
        state.mutate {
            $0.active = active
            $0.keys = keys
            $0.modal = modal
            $0.controlFrames = frames
        }
    }

    // MARK: Musluk iş parçacığı

    /// Yeni bir etkinleştirme isteğinden önce çağrılır.
    func prepare(_ windowID: UInt32) {
        state.mutate { _ = $0.rejected.remove(windowID) }
    }

    /// Pencereyi etkin uygulamanın anahtar penceresi yapmayı ana iş parçacığından ister.
    func requestKey(_ windowID: UInt32, allWindows: Bool) {
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated {
                let app = NSApplication.shared
                guard let window = app.window(withWindowNumber: Int(windowID)),
                      window.isVisible, window.canBecomeKey,
                      app.modalWindow == nil || app.modalWindow === window else {
                    state.mutate { _ = $0.rejected.insert(windowID) }
                    return
                }
                if allWindows {
                    NSRunningApplication.current.activate(options: [.activateAllWindows])
                }
                app.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
                refresh()
            }
        }
    }

    /// Tıklama bittikten sonra: pencere hâlâ anahtar/ana pencereyse en öne al.
    func orderFrontIfStillFocused(_ windowID: UInt32) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let app = NSApplication.shared
                guard app.isActive, let window = app.window(withWindowNumber: Int(windowID)),
                      window.isVisible, window.isKeyWindow || window.isMainWindow else { return }
                window.orderFront(nil)
            }
        }
    }
}
