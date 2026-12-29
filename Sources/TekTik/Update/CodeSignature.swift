import Foundation
import Security

/// Güncellemenin gerçekten "bizden" geldiğini doğrulamanın tek ölçütü: kod imzası.
///
/// Çalışan TekTık'ın kendi "belirlenmiş gereksinimi" (designated requirement) alınır; yerel kimlikle imzalı
/// derlemelerde bu `identifier "com.tektik.app" and certificate leaf = H"…"` biçimindedir. İndirilen paket
/// ancak imza mührü sağlamsa VE bu gereksinimi karşılıyorsa kabul edilir. Yani GitHub hesabı ya da indirme
/// yolu ele geçirilse bile, imzalama anahtarına sahip olmayan biri kurulabilir bir güncelleme üretemez.
/// macOS da verilen denetim iznini aynı gereksinime bağladığı için kabul edilen güncelleme izni korur.
enum CodeSignature {
    struct Identity {
        let requirement: SecRequirement
        let requirementText: String
        /// Geçici (ad-hoc) imzada gereksinim yalnızca o derlemenin özetidir: hiçbir güncelleme onu karşılayamaz.
        let isAdHoc: Bool
    }

    enum Failure: Error, Equatable {
        case unreadable(OSStatus)
        case invalid(OSStatus, String)
    }

    /// Çalışan sürecin imza kimliği. İmzasız derlemelerde `nil`.
    static func own() -> Identity? {
        var codeRef: SecCode?
        guard SecCodeCopySelf([], &codeRef) == errSecSuccess, let code = codeRef else { return nil }
        var staticRef: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticRef) == errSecSuccess, let staticCode = staticRef else { return nil }
        var requirementRef: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(staticCode, [], &requirementRef) == errSecSuccess,
              let requirement = requirementRef else { return nil }
        // Diskteki paketten okunan gereksinimi, ÇALIŞAN sürecin de karşıladığından emin ol: paket biz
        // çalışırken değiştirildiyse başkasının gereksinimini benimsemeyelim.
        guard SecCodeCheckValidity(code, [], requirement) == errSecSuccess else { return nil }
        var textRef: CFString?
        guard SecRequirementCopyString(requirement, [], &textRef) == errSecSuccess, let text = textRef as String? else { return nil }

        var infoRef: CFDictionary?
        var adHoc = true
        if SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &infoRef) == errSecSuccess,
           let info = infoRef as? [String: Any] {
            let flags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
            let certificates = info[kSecCodeInfoCertificates as String] as? [Any] ?? []
            adHoc = flags & 0x0002 != 0 || certificates.isEmpty   // kSecCodeSignatureAdhoc
        }
        return Identity(requirement: requirement, requirementText: text, isAdHoc: adHoc)
    }

    /// Diskteki paketin mührünün sağlam olduğunu ve `requirement`'ı karşıladığını doğrular.
    static func verify(bundleAt url: URL, satisfies requirement: SecRequirement) -> Result<Void, Failure> {
        var staticRef: SecStaticCode?
        let created = SecStaticCodeCreateWithPath(url as CFURL, [], &staticRef)
        guard created == errSecSuccess, let staticCode = staticRef else { return .failure(.unreadable(created)) }
        // Tüm mimariler, iç içe kodlar ve katı kurallar: mühürlü bir dosyadaki değişiklik, paketin dışını
        // gösteren bir sembolik bağ ya da mühür dışı yan veri (genişletilmiş öznitelik) reddedilir.
        // DİKKAT: mühür kuralları bazı adları (.DS_Store, PkgInfo, locversion.plist) ve boş klasörleri
        // kapsamaz; onları `UpdateInstaller.verifyArchive` içindeki içerik denetimi (BundleContents) yakalar.
        // (Sistem güven zinciri bilerek ARANMAZ: kimlik kendinden imzalıdır; ölçüt, gereksinimdeki sertifika özetidir.)
        // kSecCSRestrictSymlinks ve kSecCSRestrictSidebandData yalnızca kSecCSStrictValidate ile birlikte etkilidir.
        // kSecCSNoNetworkAccess: iptal denetimi için ağa çıkıp takılmasın (kendinden imzalı kimlikte iptal yoktur).
        // kSecCSConsiderExpiration bilerek YOK: sertifikanın süresi dolsa da kurulu kopyalar doğrulamayı sürdürür.
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate
                               | kSecCSRestrictSymlinks | kSecCSRestrictSidebandData | SecCSFlags.noNetworkAccess.rawValue)
        var errorRef: Unmanaged<CFError>?
        let status = SecStaticCodeCheckValidityWithErrors(staticCode, flags, requirement, &errorRef)
        let detail = errorRef.map { CFErrorCopyDescription($0.takeRetainedValue()) as String? ?? "" } ?? ""
        guard status == errSecSuccess else { return .failure(.invalid(status, detail)) }
        // Paketin KENDİ gereksinimi de bizimkiyle aynı olmalı: yoksa bu güncellemeden sonraki güncellemeler
        // (ve macOS'in izni bağladığı kimlik) sessizce başka bir kimliğe kayardı.
        var ownRef: SecRequirement?, ownText: CFString?, expectedText: CFString?
        guard SecCodeCopyDesignatedRequirement(staticCode, [], &ownRef) == errSecSuccess, let own = ownRef,
              SecRequirementCopyString(own, [], &ownText) == errSecSuccess,
              SecRequirementCopyString(requirement, [], &expectedText) == errSecSuccess,
              let found = ownText as String?, let expected = expectedText as String?, found == expected else {
            return .failure(.invalid(errSecCSReqFailed, "paketin imza gereksinimi farklı"))
        }
        return .success(())
    }
}
