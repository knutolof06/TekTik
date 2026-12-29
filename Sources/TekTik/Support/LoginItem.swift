import Foundation
import ServiceManagement

/// "Oturum açılışında başlat" (SMAppService). Uygulama bir .app paketi içinden çalışmıyorsa kullanılamaz.
enum LoginItem {
    static var isAvailable: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    static var isEnabled: Bool {
        guard isAvailable else { return false }
        return SMAppService.mainApp.status == .enabled
    }

    /// Kullanıcının Sistem Ayarları > Oturum Açma Öğeleri'nde onay vermesi gerekiyor mu?
    static var requiresApproval: Bool {
        guard isAvailable else { return false }
        return SMAppService.mainApp.status == .requiresApproval
    }

    @discardableResult
    static func setEnabled(_ enabled: Bool) -> Result<Void, Error> {
        guard isAvailable else {
            return .failure(NSError(domain: "TekTik.LoginItem", code: 1, userInfo: [
                NSLocalizedDescriptionKey: T("Uygulama bir .app paketi olarak çalışmıyor.",
                                             "The app is not running from an .app bundle.")
            ]))
        }
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled { try SMAppService.mainApp.register() }
            } else {
                if SMAppService.mainApp.status != .notRegistered { try SMAppService.mainApp.unregister() }
            }
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    static func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
