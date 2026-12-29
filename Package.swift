// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "TekTik",
    platforms: [.macOS(.v13)],
    targets: [
        // Saf karar mantığı: AppKit'e, izinlere ve özel API'lere bağlı değildir; birim testleri burada koşar.
        .target(name: "TekTikCore", path: "Sources/TekTikCore"),
        .executableTarget(name: "TekTik", dependencies: ["TekTikCore"], path: "Sources/TekTik"),
        .testTarget(name: "TekTikCoreTests", dependencies: ["TekTikCore"], path: "Tests/TekTikCoreTests"),
    ],
    // Olay musluğu geri çağrıları ana aktörün dışında çalışır; Swift 5 dil kipi bu sınırı en az sürtünmeyle yönetir.
    swiftLanguageModes: [.v5]
)
