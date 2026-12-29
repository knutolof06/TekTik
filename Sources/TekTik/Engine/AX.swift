import AppKit
import ApplicationServices

/// Erişilebilirlik (AXUIElement) sorguları için ince sarmalayıcı. Tüm çağrılar hedef uygulamaya
/// eşzamanlı süreçler arası mesajdır; bu yüzden her öğeye kısa bir zaman aşımı konur.
///
/// DİKKAT: Bu çağrılar asla TekTık'ın kendi sürecine yöneltilmemelidir. Kendi sürecine giden
/// Erişilebilirlik çağrıları süreç içinde, ÇAĞIRAN iş parçacığında çalışır ve AppKit'e ana iş parçacığı
/// dışından dokunur (çökme). Kendi pencerelerimiz için `OwnWindows` kullanılır.
enum AX {
    enum Lookup<Value> {
        case value(Value)
        /// Uygulama yanıt verdi ama değer yok (ör. odaklı pencere yok).
        case none
        /// Uygulama yanıt vermedi / sorgu başarısız.
        case failed(AXError)
        /// Sorgu, tıklamayı bekletme bütçesi dolduğu için yarıda bırakıldı.
        case outOfTime
    }

    /// Uygulamanın yanıt vermediğini (takıldığını ya da erişimi reddettiğini) gösteren hatalar.
    static func isUnreachable(_ error: AXError) -> Bool {
        error == .cannotComplete || error == .apiDisabled
    }

    static func application(_ pid: pid_t, timeout: Float) -> AXUIElement {
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, timeout)
        return element
    }

    private static func copy(_ element: AXUIElement, _ attribute: String) -> (AXError, CFTypeRef?) {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return (error, value)
    }

    private static func elementValue(_ element: AXUIElement, _ attribute: String) -> Lookup<AXUIElement> {
        let (error, value) = copy(element, attribute)
        switch error {
        case .success:
            guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return .none }
            // swiftlint:disable:next force_cast
            return .value(value as! AXUIElement)
        case .noValue, .attributeUnsupported:
            return .none
        default:
            return .failed(error)
        }
    }

    /// Öğenin WindowServer pencere numarası (bir süreçler arası mesaj).
    static func windowID(of element: AXUIElement) -> Lookup<CGWindowID> {
        guard let getWindow = PrivateAPI.axGetWindow else { return .failed(.notImplemented) }
        var wid: CGWindowID = 0
        let error = getWindow(element, &wid)
        if error == .success { return wid != 0 ? .value(wid) : .none }
        return isUnreachable(error) ? .failed(error) : .none
    }

    /// Uygulamanın anahtar (klavye odağındaki) penceresi.
    static func focusedWindow(of app: AXUIElement) -> Lookup<AXUIElement> {
        elementValue(app, kAXFocusedWindowAttribute)
    }

    /// Uygulama kendini etkin (öndeki) uygulama olarak görüyor mu?
    static func isFrontmost(_ app: AXUIElement) -> Lookup<Bool> {
        let (error, value) = copy(app, kAXFrontmostAttribute)
        switch error {
        case .success:
            guard let value, CFGetTypeID(value) == CFBooleanGetTypeID() else { return .none }
            // swiftlint:disable:next force_cast
            return .value(CFBooleanGetValue((value as! CFBoolean)))
        case .noValue, .attributeUnsupported:
            return .none
        default:
            return .failed(error)
        }
    }

    static func windows(of app: AXUIElement) -> Lookup<[AXUIElement]> {
        let (error, value) = copy(app, kAXWindowsAttribute)
        switch error {
        case .success:
            guard let array = value as? [AXUIElement] else { return .none }
            return .value(array)
        case .noValue, .attributeUnsupported:
            return .none
        default:
            return .failed(error)
        }
    }

    /// Uygulamanın AXWindows listesinde verilen pencere numarasına karşılık gelen öğe.
    /// Sayfalar (sheet), açılır pencereler (popover) ve menüler bu listede yer almaz.
    /// Her pencere için bir mesaj gerekir; ilk yanıtsızlıkta ya da `deadline` geçince aramayı keser.
    /// `firstRoundTrip`, ilk mesajın (pencere listesinin) ne kadar sürdüğünü bildirir.
    static func window(of app: AXUIElement, withID wid: CGWindowID, deadline: TimeInterval,
                       firstRoundTrip: inout TimeInterval) -> Lookup<AXUIElement> {
        let asked = ProcessInfo.processInfo.systemUptime
        let list = windows(of: app)
        firstRoundTrip = ProcessInfo.processInfo.systemUptime - asked
        switch list {
        case .value(let list):
            for element in list {
                if ProcessInfo.processInfo.systemUptime >= deadline { return .outOfTime }
                switch windowID(of: element) {
                case .value(let candidate) where candidate == wid:
                    return .value(element)
                case .failed(let error):
                    return .failed(error)
                default:
                    continue
                }
            }
            return .none
        case .none:
            return .none
        case .failed(let error):
            return .failed(error)
        case .outOfTime:
            return .outOfTime
        }
    }

    /// Pencerenin başlık çubuğu düğmesi gibi alt öğeleri.
    static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        if case .value(let child) = elementValue(element, attribute) { return child }
        return nil
    }

    /// Öğenin ekrandaki çerçevesi (CoreGraphics genel uzayı: sol üst köşe başlangıç).
    /// `allowFallback` kapalıysa tek mesajla yetinilir (bekletme bütçesi azken).
    static func frame(of element: AXUIElement, allowFallback: Bool = true) -> CGRect? {
        let (error, value) = copy(element, "AXFrame")
        if error == .success, let value, CFGetTypeID(value) == AXValueGetTypeID() {
            var rect = CGRect.zero
            // swiftlint:disable:next force_cast
            if AXValueGetValue(value as! AXValue, .cgRect, &rect) { return rect }
        }
        if isUnreachable(error) || !allowFallback { return nil }
        // Yedek: konum + boyut.
        let (positionError, positionValue) = copy(element, kAXPositionAttribute)
        guard positionError == .success, let positionValue, CFGetTypeID(positionValue) == AXValueGetTypeID() else { return nil }
        let (sizeError, sizeValue) = copy(element, kAXSizeAttribute)
        guard sizeError == .success, let sizeValue, CFGetTypeID(sizeValue) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        // swiftlint:disable:next force_cast
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &origin),
              // swiftlint:disable:next force_cast
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    static func bool(_ element: AXUIElement, _ attribute: String) -> Bool? {
        let (error, value) = copy(element, attribute)
        guard error == .success, let value, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        // swiftlint:disable:next force_cast
        return CFBooleanGetValue((value as! CFBoolean))
    }

    @discardableResult
    static func raise(_ window: AXUIElement) -> AXError {
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
    }

    @discardableResult
    static func setBool(_ element: AXUIElement, _ attribute: String, _ value: Bool) -> AXError {
        AXUIElementSetAttributeValue(element, attribute as CFString, (value ? kCFBooleanTrue : kCFBooleanFalse)!)
    }
}
