import AppKit
import TekTikCore

/// "Bu noktadaki tıklamayı hangi pencere alır?" sorusunun yanıtı.
enum WindowHitTest {
    /// Önce WindowServer'ın kendi isabet testini (fare olaylarını yok sayan saydam katmanları da doğru
    /// hesaba katar, mikrosaniyeler sürer), o yoksa herkese açık pencere listesini kullanır.
    static func window(at point: CGPoint, ignoring ignored: Set<UInt32>) -> WindowSnapshot? {
        if let hit = serverHit(at: point, ignoring: ignored) { return hit }
        return HitTester.topWindow(at: point, in: onScreenWindows(), ignoring: ignored)
    }

    // MARK: WindowServer isabet testi

    private static let connection: Int32? = PrivateAPI.mainConnectionID.map { $0() }

    private static func serverHit(at point: CGPoint, ignoring ignored: Set<UInt32>) -> WindowSnapshot? {
        guard let cid = connection, cid != 0,
              let find = PrivateAPI.findWindowAndOwner,
              let connectionPID = PrivateAPI.connectionGetPID,
              let windowLevel = PrivateAPI.getWindowLevel else { return nil }

        var screenPoint = point
        var windowPoint = CGPoint.zero
        var wid: UInt32 = 0
        var ownerConnection: Int32 = 0
        guard find(cid, 0, 1, 0, &screenPoint, &windowPoint, &wid, &ownerConnection) == .success, wid != 0 else {
            return nil
        }
        // Kendi katman penceremize denk geldiysek bir altındakine bak (en fazla birkaç kez).
        var attempts = 0
        while ignored.contains(wid), attempts < 4 {
            attempts += 1
            var below: UInt32 = 0
            var belowConnection: Int32 = 0
            screenPoint = point
            guard find(cid, Int32(bitPattern: wid), -1, 0, &screenPoint, &windowPoint, &below, &belowConnection) == .success,
                  below != 0, below != wid else { return nil }
            wid = below
            ownerConnection = belowConnection
        }
        if ignored.contains(wid) { return nil }

        var pid: pid_t = 0
        var level: Int32 = 0
        guard connectionPID(ownerConnection, &pid) == .success, pid > 0,
              windowLevel(cid, wid, &level) == .success else { return nil }
        // Sınırlar isabet testinde zaten kullanıldı; anlık görüntüde tek noktalık bir dikdörtgen yeterli.
        // (Gerçek sınırlar gerektiğinde `onScreenWindows()` listesinden okunur.)
        return WindowSnapshot(id: wid, pid: pid, layer: Int(level),
                              bounds: CGRect(origin: point, size: CGSize(width: 1, height: 1)))
    }

    // MARK: Yedek: herkese açık pencere listesi

    static func onScreenWindows() -> [WindowSnapshot] {
        guard let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        return raw.compactMap { info in
            guard let number = info[kCGWindowNumber as String] as? Int,
                  let pid = info[kCGWindowOwnerPID as String] as? Int,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else { return nil }
            return WindowSnapshot(id: UInt32(truncatingIfNeeded: number),
                                  pid: Int32(truncatingIfNeeded: pid),
                                  layer: info[kCGWindowLayer as String] as? Int ?? 0,
                                  bounds: bounds,
                                  alpha: info[kCGWindowAlpha as String] as? Double ?? 1,
                                  ownerName: info[kCGWindowOwnerName as String] as? String)
        }
    }
}
