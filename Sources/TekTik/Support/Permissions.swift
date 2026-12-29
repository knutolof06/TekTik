import AppKit
import ApplicationServices

/// TekTık'ın ihtiyaç duyduğu tek izin: diğer uygulamaları denetleme (Erişilebilirlik).
///
/// macOS 27.3 bu izni ikiye böldü:
///  * "Sistem ve Uygulama Korumasını Geçersiz Kılma" › "Sistem Korumalarını Geçersiz Kıl"  → tüm uygulamalar (TAM)
///  * aynı bölmede "Uygulama Seç"                                                         → yalnızca seçilenler (SINIRLI)
/// Etkin bir olay musluğu (tıklamayı tutup bırakabilmek) yalnızca TAM izinle çalışır. Sınırlı izinle
/// musluk kurmak WindowServer'ı yavaşlatabildiği için TekTık o durumda hiç musluk kurmaz.
enum Permissions {
    enum Trust: Equatable {
        case full
        case limited
        case none
    }

    /// macOS 27.3 ve sonrası: izin yeni "Geçersiz Kılma" bölmesinden verilir.
    static var usesProtectionOverridePane: Bool {
        if #available(macOS 27.3, *) { return true }
        return false
    }

    static var trust: Trust {
        if #available(macOS 27.3, *) {
            let options: [String: Any] = [
                kAXTrustedCheckOptionTargetBundleIdentifier as String: kAXTrustedCheckTargetAllApplications
            ]
            if AXIsProcessTrustedWithOptions(options as CFDictionary) { return .full }
            return AXIsProcessTrusted() ? .limited : .none
        }
        return AXIsProcessTrusted() ? .full : .none
    }

    /// Sistemin izin isteğini tetikler ve uygulamayı ilgili listeye "son isteyenler" olarak ekler.
    /// (macOS 27.3'te pencere her zaman çıkmayabilir; bu yüzden arayüz adımları ayrıca yazılı gösterir.)
    static func prompt() {
        var options: [String: Any] = ["AXTrustedCheckOptionPrompt": true]
        if #available(macOS 27.3, *) {
            options[kAXTrustedCheckOptionTargetBundleIdentifier as String] = kAXTrustedCheckTargetAllApplications
        }
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    static func openSettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility",
            "x-apple.systempreferences:com.apple.preference.security",
        ]
        for string in candidates {
            if let url = URL(string: string), NSWorkspace.shared.open(url) { return }
        }
    }

    // MARK: Arayüz metinleri (sistemin kendi adlandırmasıyla)

    /// Sistem Ayarları'ndaki bölmenin adı.
    static var paneName: String {
        usesProtectionOverridePane
            ? T("Sistem ve Uygulama Korumasını Geçersiz Kılma", "System & App Protection Override")
            : T("Erişilebilirlik", "Accessibility")
    }

    /// Durum satırlarında kullanılan kısa izin adı.
    static var shortName: String {
        usesProtectionOverridePane ? T("Denetim izni", "Control access") : T("Erişilebilirlik izni", "Accessibility access")
    }

    static var path: String {
        T("Sistem Ayarları › Gizlilik ve Güvenlik › \(paneName)", "System Settings › Privacy & Security › \(paneName)")
    }

    /// Adım adım yönerge.
    static var steps: [String] {
        if usesProtectionOverridePane {
            return [
                T("Sistem Ayarları › Gizlilik ve Güvenlik › “Sistem ve Uygulama Korumasını Geçersiz Kılma” bölmesini aç.",
                  "Open System Settings › Privacy & Security › “System & App Protection Override”."),
                T("Listede TekTık yoksa “+” ile ekle (Son İsteyenler ya da Uygulama Seç…).",
                  "If TekTık is not listed, add it with “+” (Recently Requested or Choose App…)."),
                T("“Sistem Korumalarını Geçersiz Kıl” seçeneğini seç (“Uygulama Seç” yetmez: TekTık’ın tüm pencerelerde çalışması gerekir).",
                  "Pick “Override System Protections” (“Choose Apps” is not enough: TekTık has to work in every window)."),
            ]
        }
        return [
            T("Sistem Ayarları › Gizlilik ve Güvenlik › Erişilebilirlik bölmesini aç.",
              "Open System Settings › Privacy & Security › Accessibility."),
            T("Listede TekTık’ın anahtarını aç (yoksa “+” ile ekle).",
              "Turn on the switch next to TekTık (add it with “+” if it is missing)."),
        ]
    }

    /// İzin bayatladığında (ör. uygulama yeniden derlendiğinde) kayıtları sıfırlayan komutlar.
    static var resetCommand: String {
        let id = Bundle.main.bundleIdentifier ?? "com.tektik.app"
        var command = "tccutil reset Accessibility \(id)"
        if usesProtectionOverridePane {
            command += "; tccutil reset PostEvent \(id)"
        }
        return command
    }

    /// Uygulamayı kapatıp yeniden açar (izin verildikten sonra olay musluğu kurulamıyorsa gerekir).
    static func relaunch() {
        let path = Bundle.main.bundlePath
        guard path.hasSuffix(".app") else { return }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.6; /usr/bin/open \"$0\"", path]
        try? task.run()
        NSApp.terminate(nil)
    }
}
