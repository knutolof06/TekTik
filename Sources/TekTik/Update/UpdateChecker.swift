import Foundation
import TekTikCore

/// GitHub'a "en son sürüm hangisi?" diye sorar. Gönderilen tek şey bu istektir: kullanıcıya, cihaza ya da
/// kullanıma dair hiçbir bilgi eklenmez (çerez yok, kimlik yok; yalnızca "TekTik/sürüm" tanıtımı).
enum UpdateChecker {
    enum Failure: Error, Equatable {
        case notConfigured
        /// Ağ hatası; ayrıntı sistemin kendi (yerelleştirilmiş) açıklamasıdır.
        case network(String)
        case rateLimited
        case server(Int)
        case unreadable(Unreadable)
    }

    /// Yanıt geldi ama kullanılamadı. Metne burada çevrilmez; gösterilirken, o anki dilde yazılır.
    enum Unreadable: Equatable {
        case noReply
        case tooLarge
        case unexpected
        case unknownTag(String)
    }

    struct Result {
        /// Yayımlanmış sürüm; depo henüz hiç sürüm yayımlamadıysa `nil`.
        let release: ReleaseInfo?
        /// Sürüm, API yerine yedek yoldan (sürüm sayfası yönlendirmesi) bulundu: boyut, özet ve notlar yok.
        let viaFallback: Bool
    }

    /// Bu derlemenin güncellemeleri izlediği depo ("sahip/depo"); derleme sırasında Info.plist'e yazılır.
    static var repository: String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "TekTikUpdateRepository") as? String,
              ReleaseFeed.isValidRepository(value) else { return nil }
        return value
    }

    static var currentVersion: AppVersion? {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).flatMap(AppVersion.init)
    }

    static var userAgent: String {
        "TekTik/\(currentVersion?.description ?? "0")"
    }

    static let maxResponseBytes = 2 * 1024 * 1024

    /// En son yayımlanmış sürümü sorar.
    ///
    /// Önce GitHub API'si denenir (sürüm notları, paket boyutu ve özeti buradan gelir). API yanıt vermezse
    /// (kimliksiz isteklerde IP başına saatte 60 sınırı vardır; biçim de bir gün değişebilir) tarayıcıların
    /// kullandığı sürüm sayfası yönlendirmesine bakılır. Koşullu istek (ETag) bilerek kullanılmaz: kimliksiz
    /// isteklerde sınırdan düşmez ve geri çekilen bir sürümü "hâlâ geçerli" gösterebilir.
    static func fetchLatest(repository: String) async throws -> Result {
        guard let url = ReleaseFeed.latestReleaseURL(repository: repository) else { throw Failure.notConfigured }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        // API sürümü bilerek sabitlenmez: sabitlenen sürüm emekli olunca (410) eski kurulumlar bir daha
        // güncelleme bulamazdı. Sürümsüz istek, desteklenen en eski sürümle yanıtlanır.

        // Denetim küçük bir yanıttır: kısa bir toplam süre sınırı (indirme oturumunun 15 dakikası değil).
        let session = UpdateInstaller.Download.makeSession(delegate: nil, resourceTimeout: 45)
        defer { session.invalidateAndCancel() }
        let stream: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (stream, response) = try await session.bytes(for: request, delegate: RedirectGuard(allowAPIHost: true))
        } catch {
            throw Failure.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw Failure.unreadable(.noReply) }

        let apiFailure: Failure
        switch http.statusCode {
        case 200:
            // Gövde akarken sayılır: sınır aşılırsa okumayı bırak (tamamı belleğe alındıktan SONRA değil).
            guard http.expectedContentLength <= Int64(maxResponseBytes) else { throw Failure.unreadable(.tooLarge) }
            var data = Data()
            do {
                for try await byte in stream {
                    data.append(byte)
                    guard data.count <= maxResponseBytes else { throw Failure.unreadable(.tooLarge) }
                }
            } catch let failure as Failure {
                throw failure
            } catch {
                throw Failure.network(error.localizedDescription)
            }
            do {
                return Result(release: try ReleaseFeed.parse(data, repository: repository, appName: UpdateInstaller.appName),
                              viaFallback: false)
            } catch ReleaseFeed.ParseError.unrecognizedVersion(let tag) {
                // En son sürümün etiketi sürüm numarası değil: yedek yol da aynı etiketi verir.
                throw Failure.unreadable(.unknownTag(tag))
            } catch {
                apiFailure = .unreadable(.unexpected)
            }
        case 404:
            // Depo var ama yayımlanmış sürüm yok (ya da depo görünmüyor): güncelleme yok say.
            return Result(release: nil, viaFallback: false)
        case 403, 429:
            apiFailure = http.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0" || http.statusCode == 429
                ? .rateLimited : .server(http.statusCode)
        default:
            apiFailure = .server(http.statusCode)
        }

        // Yedek yol: github.com/<depo>/releases/latest → Location: …/releases/tag/<etiket>
        guard let page = ReleaseFeed.releasesPageURL(repository: repository) else { throw apiFailure }
        var fallback = URLRequest(url: page)
        fallback.timeoutInterval = 20
        fallback.httpMethod = "HEAD"
        guard let (_, reply) = try? await session.data(for: fallback, delegate: RedirectGuard(allowAPIHost: false)),
              let redirect = reply as? HTTPURLResponse else { throw apiFailure }
        switch redirect.statusCode {
        case 301, 302, 303, 307, 308:
            guard let header = redirect.value(forHTTPHeaderField: "Location"),
                  let location = URL(string: header, relativeTo: page)?.absoluteString else { throw apiFailure }
            if let release = ReleaseFeed.releaseFromRedirect(location: location, repository: repository,
                                                             appName: UpdateInstaller.appName) {
                return Result(release: release, viaFallback: true)
            }
            // Deponun sürüm listesine yönlendirme: yayımlanmış sürüm yok. Başka her hedef (taşınmış depo,
            // tanınmayan etiket…) "güncel" sayılmaz; hata olarak kalır ki bir saat sonra yeniden denensin
            // ve elle denetimde görünsün.
            guard ReleaseFeed.isReleaseIndex(location: location, repository: repository) else { throw apiFailure }
            return Result(release: nil, viaFallback: true)
        case 404:
            return Result(release: nil, viaFallback: true)
        default:
            throw apiFailure
        }
    }

    /// Yönlendirmeleri sınırlar: API isteği yalnızca api.github.com içinde (ör. depo yeniden adlandırıldığında)
    /// yönlendirilebilir; yedek istekte yönlendirme hiç İZLENMEZ, yalnızca hedef adresi okunur.
    private final class RedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let allowAPIHost: Bool
        init(allowAPIHost: Bool) { self.allowAPIHost = allowAPIHost }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            if allowAPIHost, let url = request.url, url.scheme?.lowercased() == "https", url.host?.lowercased() == "api.github.com" {
                completionHandler(request)
            } else {
                completionHandler(nil)
            }
        }
    }
}
