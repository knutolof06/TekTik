import AppKit
import QuartzCore
import TekTikCore

/// TekTık bir tıklamayı "kurtardığında" imlecin altında beliren kısa halka animasyonu.
/// Pencere fare olaylarını yok sayar, odak almaz ve motorun isabet testinde atlanır.
@MainActor
final class RippleOverlay {
    static let side: CGFloat = 132

    private var window: NSWindow?
    private var hideWork: DispatchWorkItem?

    /// Motorun isabet testinde yok sayması gereken pencere numarası (pencere oluşturulduysa).
    var windowNumber: UInt32? {
        guard let n = window?.windowNumber, n > 0 else { return nil }
        return UInt32(n)
    }

    /// Pencereyi önceden oluşturur ki numarası motor başlamadan bilinebilsin.
    func prepare() {
        guard window == nil else { return }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.side, height: Self.side),
                         styleMask: .borderless, backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.isReleasedWhenClosed = false
        w.level = .statusBar
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        w.animationBehavior = .none
        let view = NSView(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        view.wantsLayer = true
        w.contentView = view
        // Pencere sunucusunda bir numara alması için bir kez (görünmez içerikle) sıraya sok/çıkar.
        w.orderFrontRegardless()
        w.orderOut(nil)
        window = w
    }

    /// - Parameter cgPoint: CoreGraphics genel koordinatı (sol üst başlangıç).
    func show(at cgPoint: CGPoint, style: RippleStyle) {
        guard style != .off else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { return }
        prepare()
        guard let window, let layer = window.contentView?.layer else { return }

        let origin = Self.appKitPoint(fromCG: cgPoint)
        window.setFrameOrigin(NSPoint(x: origin.x - Self.side / 2, y: origin.y - Self.side / 2))

        layer.sublayers?.forEach { $0.removeFromSuperlayer() }
        let duration: CFTimeInterval = style == .pulse ? 0.50 : 0.36
        let accent = NSColor.controlAccentColor
        let center = CGPoint(x: Self.side / 2, y: Self.side / 2)

        func ring(from r0: CGFloat, to r1: CGFloat, delay: CFTimeInterval, width: CGFloat, fill: Bool) {
            let shape = CAShapeLayer()
            shape.frame = layer.bounds
            shape.path = CGPath(ellipseIn: CGRect(x: center.x - r1, y: center.y - r1, width: r1 * 2, height: r1 * 2), transform: nil)
            shape.strokeColor = accent.cgColor
            shape.fillColor = fill ? accent.withAlphaComponent(0.18).cgColor : NSColor.clear.cgColor
            shape.lineWidth = width
            shape.opacity = 0
            layer.addSublayer(shape)

            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = r0 / r1
            scale.toValue = 1
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0.0, 0.95, 0.0]
            fade.keyTimes = [0, 0.18, 1]
            let group = CAAnimationGroup()
            group.animations = [scale, fade]
            group.duration = duration
            group.beginTime = CACurrentMediaTime() + delay
            group.timingFunction = CAMediaTimingFunction(name: .easeOut)
            group.isRemovedOnCompletion = true
            shape.add(group, forKey: "ripple")
        }

        switch style {
        case .ring:
            ring(from: 6, to: 30, delay: 0, width: 2.5, fill: false)
        case .pulse:
            ring(from: 4, to: 26, delay: 0, width: 2, fill: true)
            ring(from: 10, to: 54, delay: 0.08, width: 1.5, fill: false)
        case .off:
            break
        }

        window.orderFrontRegardless()

        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.window?.orderOut(nil)
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.16, execute: work)
    }

    /// CG genel uzayı (birincil ekranın sol üstü, y aşağı) -> AppKit ekran uzayı (birincil ekranın sol altı, y yukarı).
    static func appKitPoint(fromCG p: CGPoint) -> NSPoint {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? CGDisplayBounds(CGMainDisplayID()).height
        return NSPoint(x: p.x, y: primaryHeight - p.y)
    }
}
