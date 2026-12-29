# TekTık

**Tek tık yeter.** Pasif (arkadaki ya da etkin olmayan) bir pencereye tıkladığında pencere etkinleşir **ve aynı
tıklama işler**. Düğmeye basmak, bağlantıya tıklamak ya da metin alanına imleci koymak için ikinci kez tıklaman
gerekmez.

AutoRaise'ten farkı: TekTık **imleç hareketine tepki vermez**. İmleci bir pencerenin üzerinde gezdirmek hiçbir
şeyi öne getirmez; pencere yalnızca sen tıkladığında etkinleşir.

| | macOS (standart) | AutoRaise | **TekTık** |
|---|---|---|---|
| İmleç pencerenin üzerine gelince | hiçbir şey | pencere öne gelir | **hiçbir şey** |
| Pasif pencereye 1. tıklama | yalnızca etkinleştirir | — | **etkinleştirir + işler** |
| Düğmeye basmak için gereken tıklama | 2 | 1 (pencere zaten öne geldi) | **1** |

## Kurulum

**Kaynaktan derleyerek (önerilen):**

```bash
Scripts/build-app.sh --install
```

```bash
open /Applications/TekTik.app
```

**Hazır sürümü indirerek:** [Sürümler](https://github.com/knutolof06/TekTik/releases/latest) sayfasından
`TekTik-x.y.z.zip` dosyasını indir, aç ve `TekTik.app`'i Uygulamalar klasörüne sürükle. Paket Apple'a
onaylatılmadığı (notarize edilmediği) için ilk açılışta macOS uyarır: Sistem Ayarları › Gizlilik ve Güvenlik
bölümünün altındaki **“Yine de Aç”** düğmesiyle bir kez izin vermen gerekir.

İlk açılışta karşılama ekranı izni nasıl vereceğini adım adım gösterir:

* **macOS 27.3 ve sonrası:** Sistem Ayarları › Gizlilik ve Güvenlik › **Sistem ve Uygulama Korumasını Geçersiz
  Kılma** › TekTık › **“Sistem Korumalarını Geçersiz Kıl”**. (“Uygulama Seç” yetmez: TekTık'ın her pencerede
  çalışması gerekir.)
* **Daha eski macOS:** Sistem Ayarları › Gizlilik ve Güvenlik › **Erişilebilirlik** › TekTık.

İzin verildikten sonra menü çubuğu simgesi hâlâ uyarı gösteriyorsa menüden **TekTık'ı Yeniden Başlat**'ı seç.

Sonra **Ayarlar › Deneme Alanı**'nı aç: başka bir uygulamaya geç, deneme alanına bir kez tıkla; sayaç ilk
tıklamada artıyorsa TekTık çalışıyordur.

## Nasıl çalışır

AppKit, bir fare basışının “ilk tıklama” (yalnızca etkinleştiren tıklama) olup olmadığına, olayı işlediği anda
pencerenin anahtar pencere olup olmadığına bakarak karar verir. TekTık bu yüzden:

1. Oturum düzeyinde bir olay musluğuyla (CGEventTap) fare tuşu basışını uygulamadan **önce** görür.
2. Basışın altındaki pencereyi WindowServer'ın kendi isabet testiyle bulur. Pencere zaten anahtarsa hiçbir şeye
   dokunmaz.
3. Değilse pencereyi etkinleştirir ve hedef uygulama “etkinim, anahtar pencerem bu” diyene kadar basışı
   **birkaç milisaniye** tutar (üst sınır ayarlanabilir, varsayılan 150 ms; süre dolarsa tıklama yine de iletilir).
   Bir basış hiçbir koşulda yaklaşık yarım saniyeden uzun tutulmaz; yavaş yanıt veren uygulamalarda TekTık
   beklemek yerine tıklamayı olduğu gibi bırakır.
4. **Aynı** basış olayını değiştirmeden bırakır. Olay yeniden üretilmediği için çift tetikleme olmaz; çift
   tıklamalar ve sürüklemeler bozulmaz.

Etkinleştirme iki yoldan yapılır ve TekTık kendini onarır:

* **Hızlı yol:** WindowServer'a “bu süreç öne, bu pencere anahtar” denir (yabai / AutoRaise'in kullandığı teknik).
  Pencere sırasına dokunmaz; pencereyi öne getirme işini ardından gelen gerçek tıklama macOS'in kendi
  kurallarıyla yapar. Başka bir uygulamanın penceresine tıkladığında kullanılır.
* **Uyumlu yol:** Erişilebilirlik çağrıları (pencereye AXMain + AXRaise, uygulamaya
  `NSRunningApplication.activate`; AXFrontmost yalnızca son çare olarak ya da “tüm pencereler öne gelsin”
  seçiliyken). Pencereyi tıklamadan **önce** öne
  getirir. Şu durumlarda kullanılır: etkin uygulamanın arkadaki penceresine tıkladığında, “tüm pencereler öne
  gelsin” seçiliyken, hızlı yol 55 ms içinde sonuç vermediğinde (destek olarak; uygulama öne geçmiş ama
  etkinleşmeyi henüz işlememişse, yani yalnızca yavaşsa, destek gönderilmez), bir uygulamada hızlı yol art
  arda üç kez desteğe ihtiyaç duyduğunda ya da aynı pencerede art arda iki zaman aşımından sonraki deneme
  uyumlu yolun işe yaradığını gösterdiğinde (o uygulama için 10 dakikalığına). İstersen
  **Gelişmiş › Etkinleştirme yöntemi**nden kalıcı olarak seçebilirsin.

Tıklama bittikten sonra TekTık bir kez daha bakar: pencere hâlâ başka bir uygulamanın penceresinin
arkasında kaldıysa öne getirir (önüne tıklamadan sonra geçen bir pencere varsa dokunmaz); tıklama aslında bir
sürüklemeyse ve macOS pencereyi
bilerek öne almadıysa (önceki uygulamanın penceresi hâlâ öndeyse ve sürükleme yeni pencere açmadıysa)
etkinliği önceki uygulamaya geri verir.

## Özellikler

* Başka uygulamanın penceresi **ve** aynı uygulamanın arkadaki penceresi için ayrı anahtarlar
* İsteğe bağlı: sağ tık ve orta tuş da pencereyi öne getirsin
* **Atlama tuşu** (varsayılan ⌘): basılı tutarak tıklarsan TekTık karışmaz — macOS'in “⌘-tıkla: arkadaki
  pencereyi öne getirmeden kullan” davranışı aynen korunur
* Uygulama listesi: “listedekiler hariç her yerde” ya da “yalnızca listedekilerde”; menüden öndeki uygulamayı
  tek tıkla ekle/çıkar
* Duraklat (5 dk / 15 dk / 1 saat / 3 saat) ve genel kısayol (varsayılan ⌃⌥⌘T)
* Kurtarılan tıklamalarda imlecin altında kısa halka animasyonu (kapatılabilir)
* İstatistikler: bugün / toplam, ortalama etkinleştirme süresi, 14 günlük grafik
* **Deneme Alanı:** ilk tıklamayı bilerek kabul etmeyen bir alanla TekTık'ın çalıştığını kanıtlar
* **Tanılama günlüğü:** her tıklamada ne yapıldığını ve nedenini gösterir (yalnızca bellekte)
* Oturum açılışında başlat, Türkçe / İngilizce arayüz

## Bilerek dokunulmayanlar

* Menü çubuğu, Dock, açılır menüler, bildirimler, yüzen paneller, Mission Control, kilit ekranı ve parola
  istemleri; etkin uygulamanın sayfa (sheet) ve açılır pencereleri.
* **Bir menü açıkken dışarıya yapılan tıklama:** bu yalnızca menüyü kapatır; arkadaki pencere etkinleştirilmez.
* **Arkadaki pencerenin kapat / küçült düğmeleri:** macOS bunları uygulamayı etkinleştirmeden çalıştırır;
  TekTık araya girmez.
* **⌥-tıklama** başka bir uygulamanın penceresinde (macOS'in “o uygulamaya geç, şimdikini gizle” hareketi) ve
  ⌃-tıklama (bağlam menüsü; sağ tık seçeneği açık değilse).
* Kilitleyici bir iletişim kutusu (uyarı, dosya seçici) gösteren uygulamanın arkadaki pencereleri ve
  üzerinde sayfa (sheet) açık olan pencerenin kendisi.
* Yanıt vermeyen ya da çok yavaş yanıt veren uygulamalar (tıklama asla kilitlenmez).

Tanılama günlüğü (**Gelişmiş**) her tıklamada hangisinin geçerli olduğunu söyler.

## Bilinmesi gerekenler

* **Sürükleyip bırakma:** arkadaki bir pencereden öğe (dosya, metin, görsel) sürüklemeye başladığında o
  uygulama sürükleme boyunca etkin görünür; bıraktığında TekTık etkinliği önceki uygulamaya geri verir (hızlı
  yolda). Uyumlu yolda pencere tıklama anında öne geldiği için bu geri verme yapılmaz. macOS'in “arkadaki
  pencereden, onu hiç etkinleştirmeden sürükle” davranışını birebir istediğinde atlama tuşunu (⌘) basılı tut.
* **Aynı uygulamanın iki penceresi arasında sürükleme:** etkin uygulamanın arkadaki penceresi tıklama anında
  öne gelir (uyumlu yol). Üst üste binen iki pencere arasında sürükle-bırak yaparken kaynak pencere hedefin
  önüne geçebilir; bunu istemiyorsan atlama tuşunu basılı tut ya da **Davranış**'tan aynı uygulama
  pencereleri seçeneğini kapat.
* **Arkadaki pencerede tıklamalar artık işler:** bu, uygulamanın amacı; ama arkadaki bir pencerede yıkıcı bir
  düğmenin (ör. “Sil”) üzerine denk gelen tıklama da artık ilk seferde işler. Hassas uygulamaları listeye ekle.
* macOS 27.3'te TekTık başka bir uygulamayı etkinleştirdiğinde menü çubuğunda sistemin mavi “denetim”
  göstergesi belirebilir; bu, iznin kullanıldığını gösteren normal sistem davranışıdır.
* Uygulama, belgelenmemiş WindowServer çağrıları kullanır (çalışma anında çözülür). Hızlı yolun simgeleri bir
  gün kaybolursa uyumlu yol kullanılır. Her iki yol da “hangi pencere anahtar oldu?” doğrulaması için tek bir
  özel çağrıya (`_AXUIElementGetWindow`) dayanır; o da yoksa TekTık tıklamalara hiç karışmaz ve durumu
  “desteklenmiyor” olarak gösterir. Mac App Store'a uygun değildir.
* Hızlı yol, olay gönderme erişimi gerektirir. İzni uygulama açıkken verdiysen bu erişim yeniden başlatana
  kadar etkinleşmeyebilir; o sırada uyumlu yol kullanılır ve **Gelişmiş** bölmesi bunu belirtir.

## Güncellemeler

TekTık günde bir kez bu deponun [GitHub sürümlerine](https://github.com/knutolof06/TekTik/releases) bakar.
Yeni bir sürüm varsa ekranın köşesinde küçük bir pencere açılır: **“TekTık x.y.z hazır. Şimdi yüklemek ister
misin?”** — *Yükle*, *Daha Sonra* ya da *Neler Yeni?*. Pencere odağını çalmaz ve sen onaylamadan hiçbir şey
kurulmaz. *Yükle* dersen paket indirilir, doğrulanır, uygulamanın yerine konur ve TekTık yeniden başlar; verdiğin
izin korunur. *Daha Sonra* dersen bir gün sonra yeniden sorar.

* Elle denetim ve sürüm notları: **Ayarlar › Hakkında › Güncellemeler** (*Şimdi Denetle*, *Bu Sürümü Atla*).
  Kendiliğinden denetimi aynı yerden kapatabilirsin.
* Komut satırından (`/Applications/TekTik.app/Contents/MacOS/TekTik …`): `--check-update` (yalnızca sor),
  `--update-now` (varsa indir ve kur), `--install-update PAKET.zip` (elle indirdiğin paketi aynı doğrulamalarla
  kur). Son ikisi çalışan TekTık'ı yeniden başlatmaz; çıktıda `"restartRequired": true` görürsen TekTık'tan çıkıp
  yeniden aç.

**Güvenlik.** İndirilen paket, GitHub'dan geldi diye güvenilir sayılmaz. Ancak şu koşulların hepsi sağlanırsa
kurulur; biri bile tutmazsa kurulu uygulamaya dokunulmaz:

1. yalnızca HTTPS ile ve GitHub'ın kendi alan adlarından indirilmiştir (adres GitHub'ın yanıtından alınmaz; depo
   adı ve sürüm etiketinden kurulur). GitHub boyut ve SHA-256 özeti bildirdiyse onlar da tutmalıdır; bunlar
   yalnızca aktarım bozulmasına karşıdır, güvence sayılmaz,
2. arşivde yalnızca `TekTik.app/` altında düz dosya ve klasörler vardır (sembolik bağ, `..`, mutlak yol yok;
   adlar bayt bayt ayrıştırılır ve her dosya üst klasörüne göre, var olanın üzerine yazmadan oluşturulur;
   derinlik, ad uzunluğu ve klasör sayısı sınırlıdır, yarıda kalan açma kalıntı bırakmaz),
3. **kod imzası sağlamdır ve çalışan TekTık'ınkiyle aynı kimlikten gelir** (asıl güvence budur: GitHub hesabı
   ele geçirilse bile imzalama anahtarı olmayan biri kurulabilir bir güncelleme üretemez),
4. pakette imzanın adını saymadığı tek bir dosya ya da klasör yoktur (imza kurallarının kapsam dışı bıraktığı
   `.DS_Store` gibi adlar dahil) ve program dosyasının iç yerleşimi derleme araçlarının ürettiği biçimdedir
   (imza, işlemci dilimlerinin dosyadaki *yerini* mühürlemez; yeniden dizilmiş bir dosya açılmaz, hatta macOS'i
   çökertebilir. Bu denetim dosyayı çalıştırmadan, yalnızca başlığını okuyarak yapılır),
5. paket gerçekten TekTık'tır, bu Mac'in işlemcisinde çalışır, sürümü kurulu olandan yenidir ve duyurulan
   sürümle aynıdır.

Paket doğrulanır ama yerine konamazsa (klasöre yazma izni yok, macOS'in uygulama koruması engelledi ya da TekTık
indirildiği yerden çalışıyor) **doğrulanmış** yeni sürüm İndirilenler klasörüne bırakılır ve Finder'da gösterilir;
onu Uygulamalar'a sürüklemen yeter. İmza doğrulamasından geçmeyen bir paket için TekTık seni indirme sayfasına
yönlendirmez ve “elle de kurma” diye uyarır. Geçici (ad-hoc) imzalı derlemeler hiçbir paketi doğrulayamaz;
yalnızca yeni sürümü haber verip sürüm sayfasını açar.

**Kaynaktan derlediysen.** Depoyu indirip kendi Mac'inde derlediğin kopya, yayımlanan sürümlerden farklı bir
kimlikle imzalanır (imzalama anahtarı depoda yoktur; her Mac kendi `.signing/` klasörünü üretir). Böyle bir kopya
yayımlanan paketleri doğrulayamaz; bu yüzden onları kurmaya çalışmaz, yalnızca yeni sürümü haber verir.
Güncellemek için: `git pull`, ardından `Scripts/build-app.sh --install`.

Güncelleme kaynağı her kopyanın içine yazılıdır (`knutolof06/TekTik`). Depoyu yeniden adlandırır ya da başka bir
hesaba taşırsan GitHub eski adresi yönlendirdiği sürece güncellemeler sürer; eski ad başkasına geçerse kurulu
kopyalar güncelleme bulamaz (imza denetimi sayesinde yabancı bir paketi yine de kurmazlar).

## Gizlilik

TekTık hiçbir veri toplamaz ve göndermez. Yalnızca fare tuşu basışlarının **konumuna** bakar; klavyeni
dinlemez, tıklamanın içeriğini kaydetmez. Ayarlar ve istatistikler yalnızca bu Mac'te (UserDefaults) durur.
Ağa tek bir nedenle bağlanır: yeni sürüm var mı diye GitHub'a bakmak (ve onaylarsan o sürümü indirmek). Bu
isteklerde çerez, kimlik ya da kullanım bilgisi yoktur; yalnızca uygulamanın adı ve kurulu sürüm numarası
(`TekTik/1.0.0`) gider (sistemin kendiliğinden ekleyeceği dil tercihi başlığı sabit bir değerle değiştirilir) ve GitHub, her web isteğinde olduğu gibi IP adresini görür. Denetimi kapatırsan TekTık
ağa kendiliğinden hiç bağlanmaz.

## Geliştirme

```bash
swift test
```

```bash
Scripts/build-app.sh
```

```bash
dist/TekTik.app/Contents/MacOS/TekTik --self-check
```

* `Sources/TekTikCore` — saf karar mantığı (isabet testi, karar motoru, pencere yığını ve tıklama sonrası
  kuralları, geri çekilme tabloları, ayar modeli, istatistik); birim testli.
* `Sources/TekTik/Engine` — olay musluğu, pencere odaklayıcı, Erişilebilirlik ve WindowServer bağlamaları.
* `Sources/TekTikCore` içinde ayrıca güncellemenin saf kısmı: sürüm karşılaştırma, GitHub yanıtını çözme,
  güvenilen adresler, zamanlama, katı zip okuyucu ve paket içeriği denetimi.
* `Sources/TekTik/Update` — GitHub denetimi, indirme, imza doğrulama, yerine koyma ve yeniden başlatma.
* `Sources/TekTik/UI` — menü çubuğu, ayarlar, karşılama ekranı, deneme alanı, halka animasyonu, güncelleme
  bildirimi.

### Yeni sürüm yayımlama

1. Değişikliklerini işle (`git commit`).
2. `CHANGELOG.md` içine `## 1.1.0` başlığıyla sürüm notlarını yaz (kullanıcılar güncelleme sorusunda bunu görür).
3. Yayımla:

```bash
Scripts/release.sh 1.1.0
```

Betik sürüm numarasını `VERSION` dosyasına yazar, uygulamayı iki işlemci türü için (Apple silicon + Intel)
derleyip imzalar, imzanın önceki sürümlerle aynı kimlikten geldiğini denetler, `TekTik-1.1.0.zip` paketini kurulu
bir kopyanın yapacağı doğrulamadan geçirir, ardından değişikliği gönderir, etiketler ve GitHub'da sürümü yayımlar.
Kurulu kopyalar bir gün içinde (ya da *Şimdi Denetle* ile hemen) yeni sürümü önerir. Önce denemek için:
`Scripts/release.sh 1.1.0 --dry-run` (hiçbir şey yayımlamaz). Yarıda kalan bir yayını (ör. ağ koptu) aynı komutu
yeniden çalıştırarak sürdürebilirsin.

Güncelleme akışını yayımlamadan sınamak için: eski bir sürüm numarasıyla ayrı bir kopya derle
(`TEKTIK_VERSION=0.9.0 TEKTIK_DIST=/tmp/eski Scripts/build-app.sh`) ve o kopyaya yeni paketi kurdur
(`/tmp/eski/TekTik.app/Contents/MacOS/TekTik --install-update dist/TekTik-1.1.0.zip`). Arayüzlü akışı (indir,
kur, yeniden başlat) tıklamadan sınamak için kopyayı ayrıca `TEKTIK_TEST_HOOKS=1` ile derle ve
`TEKTIK_TEST_AUTOINSTALL=1` ortam değişkeniyle başlat: bulduğu güncellemeyi sormadan kurar (doğrulamalar aynıdır).
Bu kanca yalnızca böyle derlenen sınama kopyalarında bulunur; yayımlanan sürümlerde yoktur.

**İmzalama kimliğini yedekle.** `.signing/` klasörü GitHub'a yüklenmez (`.gitignore`) ve yalnızca bu Mac'te
durur. Kaybolursa yeni sürümleri aynı kimlikle imzalayamazsın: kurulu kopyalar güncellemeyi reddeder ve herkesin
elle yeniden kurup izni yeniden vermesi gerekir. Klasörü **proje klasörünün dışında** güvenli bir yere kopyala
(yedek proje klasöründe durursa yayın betiği durur: yanlışlıkla herkese açık depoya işlenmesin diye); başkasının
eline geçerse o da “senin adına” güncelleme imzalayabilir.

**İmza ve izin:** macOS verdiğin izni uygulamanın imzasına bağlar. Derleme betiği, yeniden derlemelerde iznin
kaybolmaması için yalnızca bu projeye ait özel bir anahtar zincirinde (`.signing/`, sistem anahtar zincirine
dokunmaz) kendinden imzalı, 25 yıl geçerli bir kimlik oluşturur. `.signing/` klasörünü silersen bir sonraki derlemede izni
yeniden vermen gerekir. Kimlik kullanılamaz durumdaysa betik sessizce geçici imzaya düşmez, durur ve ne
yapman gerektiğini söyler (`--adhoc` ile bilerek geçici imza seçebilirsin). İzin bayatlarsa: Ayarlar ›
Gelişmiş'teki sıfırlama komutunu çalıştır.
