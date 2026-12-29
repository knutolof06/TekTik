import AppKit

/// Çalışan TekTık'a "ayarlarını göster" demek için kullanılan dağıtık bildirim.
let showSettingsNotification = Notification.Name("com.tektik.app.showSettings")

MainActor.assumeIsolated {
    CommandLineTools.runIfRequested()
}

// Aynı anda yalnızca bir TekTık çalışsın: ikinci kopya, çalışana ayarlarını açtırıp çıkar.
if let bundleID = Bundle.main.bundleIdentifier {
    let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        // Listede görünüp gerçekte kapanmış bir süreç (ör. güncelleme sonrası yeniden başlatma anı) sayılmaz.
        .filter { $0.processIdentifier != getpid() && !$0.isTerminated && kill($0.processIdentifier, 0) == 0 }
    if !others.isEmpty {
        DistributedNotificationCenter.default().postNotificationName(showSettingsNotification, object: nil,
                                                                     userInfo: nil, deliverImmediately: true)
        exit(0)
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    // Temsilci, uygulama çalıştığı sürece yaşamalı (NSApplication.delegate zayıf bir başvurudur).
    withExtendedLifetime(delegate) {
        app.run()
    }
}
