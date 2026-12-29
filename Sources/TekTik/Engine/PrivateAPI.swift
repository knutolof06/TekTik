import AppKit
import ApplicationServices

/// Belgelenmemiş WindowServer (SkyLight) ve HIServices çağrıları.
///
/// Hepsi çalışma anında `dlsym` ile çözülür: bir simge gelecekteki bir macOS sürümünde kaybolursa
/// uygulama çökmez, ilgili işlev `nil` olur. Hızlı yolun simgeleri eksikse uyumlu yol kullanılır;
/// `_AXUIElementGetWindow` eksikse (pencere doğrulaması yapılamaz) TekTık tıklamalara hiç karışmaz.
enum PrivateAPI {
    typealias GetProcessForPIDFn = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    typealias GetProcessPIDFn = @convention(c) (UnsafePointer<ProcessSerialNumber>, UnsafeMutablePointer<pid_t>) -> OSStatus
    typealias GetFrontProcessFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    typealias SetFrontProcessFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UInt32, UInt32) -> CGError
    typealias PostEventRecordFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError
    typealias AXGetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    typealias MainConnectionFn = @convention(c) () -> Int32
    typealias FindWindowFn = @convention(c) (Int32, Int32, Int32, Int32,
                                              UnsafeMutablePointer<CGPoint>, UnsafeMutablePointer<CGPoint>,
                                              UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<Int32>) -> CGError
    typealias ConnectionGetPIDFn = @convention(c) (Int32, UnsafeMutablePointer<pid_t>) -> CGError
    typealias GetWindowLevelFn = @convention(c) (Int32, UInt32, UnsafeMutablePointer<Int32>) -> CGError

    /// _SLPSSetFrontProcessWithOptions kipleri
    static let kCPSAllWindows: UInt32 = 0x100
    static let kCPSUserGenerated: UInt32 = 0x200

    private static let skyLight: UnsafeMutableRawPointer? =
        dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)

    private static func symbol<T>(_ name: String, as type: T.Type) -> T? {
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        guard let pointer = dlsym(rtldDefault, name) ?? skyLight.flatMap({ dlsym($0, name) }) else { return nil }
        return unsafeBitCast(pointer, to: T.self)
    }

    static let getProcessForPID = symbol("GetProcessForPID", as: GetProcessForPIDFn.self)
    static let getProcessPID = symbol("GetProcessPID", as: GetProcessPIDFn.self)
    static let getFrontProcess = symbol("_SLPSGetFrontProcess", as: GetFrontProcessFn.self)
    static let setFrontProcessWithOptions = symbol("_SLPSSetFrontProcessWithOptions", as: SetFrontProcessFn.self)
    static let postEventRecordTo = symbol("SLPSPostEventRecordTo", as: PostEventRecordFn.self)
    static let axGetWindow = symbol("_AXUIElementGetWindow", as: AXGetWindowFn.self)
    static let mainConnectionID = symbol("SLSMainConnectionID", as: MainConnectionFn.self)
    static let findWindowAndOwner = symbol("SLSFindWindowAndOwner", as: FindWindowFn.self)
    static let connectionGetPID = symbol("SLSConnectionGetPID", as: ConnectionGetPIDFn.self)
    static let getWindowLevel = symbol("SLSGetWindowLevel", as: GetWindowLevelFn.self)

    /// Tek pencereyi hedefleyen hızlı odaklama yolunun simgeleri var mı?
    static var canFocusByWindowID: Bool {
        getProcessForPID != nil && setFrontProcessWithOptions != nil && postEventRecordTo != nil
    }

    /// Bir Erişilebilirlik öğesinin hangi pencere olduğu sorulabiliyor mu? Bu olmadan "tıklanan pencere
    /// anahtar oldu mu?" doğrulanamaz; her iki yol da buna dayanır.
    static var canVerifyKeyWindow: Bool { axGetWindow != nil }

    /// Bu süreç başka süreçlere olay kaydı gönderebilir mi? (Hızlı yolun "anahtar pencere yap" kayıtları
    /// bunu gerektirir.) İstem göstermez. İzin uygulama açıkken verildiyse yeniden başlatana kadar
    /// `false` kalabilir; o durumda uyumlu yol kullanılır.
    static func canPostEvents() -> Bool {
        CGPreflightPostEventAccess()
    }

    /// WindowServer'a göre en öndeki uygulamanın pid'i (uygulamanın kendisi henüz haberdar olmasa bile).
    static func frontmostPID() -> pid_t? {
        if let getFront = getFrontProcess, let getPID = getProcessPID {
            var psn = ProcessSerialNumber()
            var pid: pid_t = 0
            if getFront(&psn) == noErr, getPID(&psn, &pid) == noErr, pid > 0 {
                return pid
            }
        }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier
    }

    static func psn(for pid: pid_t) -> ProcessSerialNumber? {
        guard let getProcessForPID else { return nil }
        var psn = ProcessSerialNumber()
        guard getProcessForPID(pid, &psn) == noErr else { return nil }
        return psn
    }
}
