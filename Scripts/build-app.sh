#!/bin/bash
# TekTık'ı derler ve dist/TekTik.app paketini üretir.
#
#   Scripts/build-app.sh                 derle + paketle + imzala
#   Scripts/build-app.sh --install       ayrıca /Applications içine kopyala
#   Scripts/build-app.sh --adhoc         kalıcı yerel kimlik yerine geçici (ad-hoc) imza kullan
#
# Sürüm numarası VERSION dosyasından okunur (yeni sürüm yayımlamak için: Scripts/release.sh).
# Ortam değişkenleri (çoğunlukla sınama içindir):
#   TEKTIK_VERSION=0.9.0        VERSION dosyası yerine bu sürüm numarasını kullan
#   TEKTIK_DIST=/tmp/cikti      paketi dist/ yerine buraya üret
#   TEKTIK_UPDATE_REPO=kisi/depo  uygulamanın güncellemeleri izleyeceği GitHub deposu (boş: denetim kapalı)
#   TEKTIK_REQUIRE_UNIVERSAL=1  evrensel (Apple silicon + Intel) derleme başarısızsa tek mimariye düşme, dur
#   TEKTIK_TEST_HOOKS=1         sınama kancalarını derle (README › Geliştirme). Böyle bir derleme YAYIMLANMAZ.
#   TEKTIK_RELEASE_BUILD=1      yayın derlemesi (Scripts/release.sh verir): "kaynaktan derlendi" işareti konmaz
#
# İmza hakkında: macOS, verdiğin denetim iznini uygulamanın imzasına bağlar. Geçici (ad-hoc) imzada her
# yeniden derleme izni geçersiz kılar. Bu yüzden betik, yalnızca bu projeye ait, sistem anahtar zincirine
# DOKUNMAYAN özel bir anahtar zincirinde (.signing/) kendinden imzalı bir kod imzalama kimliği oluşturur ve
# her derlemede onu kullanır; böylece izin yeniden derlemelerde korunur.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

APP_NAME="TekTik"
BUNDLE_ID="com.tektik.app"
VERSION="${TEKTIK_VERSION:-$(tr -d '[:space:]' < "$ROOT/VERSION")}"
if ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
  echo "geçersiz sürüm numarası: '$VERSION' (beklenen biçim: 1.2.3)" >&2; exit 2
fi
# Uygulama yeni sürümleri bu deponun GitHub sürümlerinde arar. Çatalladıysan kendi deponla değiştir.
UPDATE_REPO="${TEKTIK_UPDATE_REPO-knutolof06/TekTik}"
if [ -n "$UPDATE_REPO" ] && ! [[ "$UPDATE_REPO" =~ ^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9._-]+$ ]]; then
  echo "geçersiz depo adı: '$UPDATE_REPO' (beklenen biçim: kisi/depo)" >&2; exit 2
fi
BUILD="$(date +%Y%m%d.%H%M)"
SIGN_NAME="TekTik Local Signing"
SIGN_DIR="$ROOT/.signing"
DIST="${TEKTIK_DIST:-$ROOT/dist}"
APP="$DIST/$APP_NAME.app"

INSTALL=0
ADHOC=0
for arg in "$@"; do
  case "$arg" in
    --install) INSTALL=1 ;;
    --adhoc) ADHOC=1 ;;
    *) echo "bilinmeyen seçenek: $arg" >&2; exit 2 ;;
  esac
done

STAGE_DIR=""
KEY_TMP=""
# Paket önce burada kurulup imzalanır; ancak imza doğrulanınca dist/ içine taşınır. Böylece başarısız ya da
# yarıda kesilen bir çalıştırma, dist/ içinde imzasız bir paket bırakmaz ve önceki sağlam paketi bozmaz.
WORK_DIR="$DIST/.staging"
# Yarıda kesilirse (Ctrl-C, terminalin kapanması) geçici klasörlerde anahtar, parola ya da yarım paket bırakma.
cleanup_keys() {
  if [ -n "$STAGE_DIR" ]; then
    security delete-keychain "$STAGE_DIR/tektik-signing.keychain-db" >/dev/null 2>&1 || true
    rm -rf "$STAGE_DIR"
    STAGE_DIR=""
  fi
  if [ -n "$KEY_TMP" ]; then
    rm -rf "$KEY_TMP"
    KEY_TMP=""
  fi
}
cleanup() {
  cleanup_keys
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT TERM

echo "▸ Derleniyor (release)…"
# Süzgeç yalnızca grep'in "eşleşme yok" durumunu yutar; derleme hatası (pipefail ile) betiği durdurur.
# Böylece derleme başarısızken eski ikili dosya paketlenip "hazır" denmez.
# Evrensel ikili (Apple silicon + Intel): macOS 13 hâlâ Intel Mac'lerde çalışır. Araç zinciri iki mimariyi
# birden derleyemiyorsa yalnızca bu Mac'in mimarisi derlenir ve bu açıkça yazılır.
ARCH_FLAGS=(--arch arm64 --arch x86_64)
# Sınama kancaları yalnızca istenirse derlenir (yayın betiği bu değişkeni temizler).
EXTRA_FLAGS=()
if [ "${TEKTIK_TEST_HOOKS:-0}" = "1" ]; then
  EXTRA_FLAGS=(-Xswiftc -DTEKTIK_TEST_HOOKS)
  echo "  (sınama kancaları açık: bu derleme yayımlanmamalı)"
fi
if ! swift build -c release "${ARCH_FLAGS[@]}" ${EXTRA_FLAGS[@]+"${EXTRA_FLAGS[@]}"} 2>&1 | { grep -E "error|warning: unre|Compiling|Build complete" || true; }; then
  if [ "${TEKTIK_REQUIRE_UNIVERSAL:-0}" = "1" ]; then
    echo "evrensel (arm64 + x86_64) derleme başarısız; tek mimarili paket üretilmedi." >&2
    exit 1
  fi
  echo "  evrensel derleme başarısız; yalnızca $(uname -m) için derleniyor…" >&2
  ARCH_FLAGS=()
  swift build -c release ${EXTRA_FLAGS[@]+"${EXTRA_FLAGS[@]}"} 2>&1 | { grep -E "error|warning: unre|Compiling|Build complete" || true; }
fi
BIN="$(swift build -c release ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} ${EXTRA_FLAGS[@]+"${EXTRA_FLAGS[@]}"} --show-bin-path)/$APP_NAME"
[ -x "$BIN" ] || { echo "derleme çıktısı bulunamadı: $BIN" >&2; exit 1; }
echo "  mimariler: $(lipo -archs "$BIN" 2>/dev/null || uname -m)"

echo "▸ Paket hazırlanıyor…"
FINAL_APP="$APP"
rm -rf "$WORK_DIR"
APP="$WORK_DIR/$APP_NAME.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$APP_NAME"
sed -e "s/__BUNDLE_ID__/$BUNDLE_ID/" -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" \
    -e "s|__UPDATE_REPO__|$UPDATE_REPO|" \
  "$ROOT/Resources/Info.plist" > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null

ICNS="$ROOT/Resources/AppIcon.icns"
if [ ! -f "$ICNS" ] || [ "$ROOT/Scripts/make-icon.swift" -nt "$ICNS" ]; then
  echo "▸ Simge çiziliyor…"
  ICON_TMP="$(mktemp -d)"
  swift "$ROOT/Scripts/make-icon.swift" "$ICON_TMP/AppIcon.iconset" >/dev/null
  iconutil -c icns "$ICON_TMP/AppIcon.iconset" -o "$ICNS"
  rm -rf "$ICON_TMP"
fi
cp "$ICNS" "$APP/Contents/Resources/AppIcon.icns"

# Kimliğin anahtar zincirinde gerçekten bulunduğunu doğrular (dosyaların varlığı yetmez).
identity_usable() {
  local kc="$1" pwfile="$2" ids
  [ -f "$kc" ] && [ -f "$pwfile" ] || return 1
  security unlock-keychain -p "$(cat "$pwfile")" "$kc" 2>/dev/null || return 1
  ids="$(security find-identity -p codesigning "$kc" 2>/dev/null)" || return 1
  case "$ids" in *"$SIGN_NAME"*) return 0 ;; *) return 1 ;; esac
}

# Kimliği geçici bir klasörde, her adımı denetleyerek oluşturur; ancak tümü başarılıysa .signing/ adını alır.
# Sertifika 25 yıl geçerlidir ve YENİLENEMEZ: kurulu kopyalar ve macOS'in verdiği izin tam olarak bu sertifikaya
# bağlıdır (süre dolunca yalnızca yeni sürüm imzalanamaz; kurulu kopyalar çalışmayı ve doğrulamayı sürdürür).
# Böylece yarım kalmış bir .signing/ asla oluşmaz.
create_identity() {
  local stage pw kc tmp
  stage="$(mktemp -d "$ROOT/.signing.XXXXXX")" || return 1
  STAGE_DIR="$stage"
  chmod 700 "$stage" || return 1
  kc="$stage/tektik-signing.keychain-db"
  tmp="$(mktemp -d)" || return 1
  KEY_TMP="$tmp"
  pw="$(/usr/bin/openssl rand -hex 24)" || return 1
  if ( umask 077; printf '%s' "$pw" > "$stage/password" ) \
     && /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 9125 -subj "/CN=$SIGN_NAME" \
          -addext "keyUsage=critical,digitalSignature" -addext "extendedKeyUsage=critical,codeSigning" \
          -addext "basicConstraints=critical,CA:FALSE" \
          -keyout "$tmp/key.pem" -out "$tmp/cert.pem" >/dev/null 2>&1 \
     && /usr/bin/openssl pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" -name "$SIGN_NAME" \
          -out "$tmp/id.p12" -passout "pass:$pw" >/dev/null 2>&1 \
     && security create-keychain -p "$pw" "$kc" \
     && security set-keychain-settings "$kc" \
     && security unlock-keychain -p "$pw" "$kc" \
     && security import "$tmp/id.p12" -k "$kc" -P "$pw" -T /usr/bin/codesign >/dev/null \
     && security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$pw" "$kc" >/dev/null 2>&1 \
     && identity_usable "$kc" "$stage/password" \
     && mv "$stage" "$SIGN_DIR"; then
    STAGE_DIR=""   # artık .signing/ adını aldı; temizlikte silinmemeli
    cleanup_keys
    return 0
  fi
  cleanup_keys
  return 1
}

# Başarılıysa SIGN_KEYCHAIN değişkenini doldurur.
ensure_identity() {
  local kc="$SIGN_DIR/tektik-signing.keychain-db" pwfile="$SIGN_DIR/password"
  if [ -e "$SIGN_DIR" ]; then
    if identity_usable "$kc" "$pwfile"; then
      SIGN_KEYCHAIN="$kc"
      return 0
    fi
    # Var olan kimlik kendiliğinden SİLİNMEZ: silmek, verdiğin denetim iznini geçersiz kılar.
    echo "  .signing/ içindeki yerel kimlik kullanılamıyor (bozuk ya da yarım)." >&2
    echo "  Yeniden oluşturmak için klasörü kendin sil:  rm -rf \"$SIGN_DIR\"" >&2
    echo "  (Yeni kimlikle imzalanan uygulamaya izni yeniden vermen gerekir.)" >&2
    return 1
  fi
  echo "▸ Yerel imzalama kimliği oluşturuluyor (.signing/)…"
  # Kilit açma durumu klasör yeniden adlandırılınca taşınmaz: son konumda yeniden aç ve doğrula.
  # (Yoksa ilk derlemede codesign kilitli anahtar zinciriyle karşılaşır ve parola sorar.)
  create_identity && identity_usable "$kc" "$pwfile" || { echo "  yerel kimlik oluşturulamadı." >&2; return 1; }
  SIGN_KEYCHAIN="$kc"
}

sign_adhoc() {
  echo "▸ Geçici (ad-hoc) imza atılıyor…"
  codesign --force --options runtime --sign - --identifier "$BUNDLE_ID" "$APP"
}

SIGN_KEYCHAIN=""
if [ "$ADHOC" -eq 1 ]; then
  sign_adhoc
elif ensure_identity; then
  # Yerel kimlik sağlamken imzalama başarısız olursa bu bir hatadır: sessizce ad-hoc imzaya düşülmez
  # (ad-hoc imza, daha önce verilen izni geçersiz kılardı).
  codesign --force --options runtime --keychain "$SIGN_KEYCHAIN" --sign "$SIGN_NAME" --identifier "$BUNDLE_ID" "$APP"
  # Bu derleme, yayımlanan sürümlerle aynı kimliği mi taşıyor? Depoyu indirip kendi Mac'inde derleyen birinin
  # .signing/ klasörü (ve dolayısıyla imzası) farklıdır: yayımlanan paketler o kopyada "başka kaynaktan" diye
  # reddedilirdi. Böyle derlemeler işaretlenir; uygulama güncellemeyi kurmaya çalışmaz, "yeniden derle" der.
  IDENTITY_FILE="$ROOT/Resources/release-identity.txt"
  if [ "${TEKTIK_RELEASE_BUILD:-0}" != "1" ] && [ -f "$IDENTITY_FILE" ]; then
    EXPECTED="$(grep -v '^#' "$IDENTITY_FILE" | sed -e '/^[[:space:]]*$/d' | head -1)"
    ACTUAL="$(codesign -d -r- "$APP" 2>&1 | sed -n 's/^designated => //p')"
    if [ "$ACTUAL" != "$EXPECTED" ]; then
      /usr/libexec/PlistBuddy -c 'Add :TekTikSourceBuild bool true' "$APP/Contents/Info.plist"
      codesign --force --options runtime --keychain "$SIGN_KEYCHAIN" --sign "$SIGN_NAME" --identifier "$BUNDLE_ID" "$APP"
      echo "  (kaynaktan derleme: imza yayın kimliğinden farklı; bu kopya güncellemeleri kendisi kurmaz,"
      echo "   yeni sürüm çıkınca haber verir — güncellemek için: git pull && Scripts/build-app.sh --install)"
    fi
  fi
  echo "▸ Yerel kimlikle imzalandı ($SIGN_NAME)."
else
  echo "✗ Yerel kimlikle imzalanamadı. Geçici imza için:  Scripts/build-app.sh --adhoc" >&2
  echo "  (Geçici imzada her yeniden derlemeden sonra izni yeniden vermen gerekir.)" >&2
  exit 1
fi
codesign --verify --strict "$APP"
rm -rf "$FINAL_APP"
mv "$APP" "$FINAL_APP"
APP="$FINAL_APP"

echo "✓ Hazır: $APP"
codesign -dv "$APP" 2>&1 | grep -E "^(Identifier|Signature|Authority|TeamIdentifier|CodeDirectory)" | sed 's/^/    /' || true

if [ "$INSTALL" -eq 1 ]; then
  DEST="/Applications/$APP_NAME.app"
  echo "▸ $DEST konumuna kuruluyor…"
  WAS_RUNNING=0
  if pgrep -x "$APP_NAME" >/dev/null 2>&1; then
    WAS_RUNNING=1
    # Nazikçe kapat (TERM: uygulama istatistiklerini kaydedip çıkar) ve gerçekten kapandığını bekle.
    pkill -TERM -x "$APP_NAME" >/dev/null 2>&1 || true
    for _ in $(seq 1 25); do
      pgrep -x "$APP_NAME" >/dev/null 2>&1 || break
      sleep 0.2
    done
    if pgrep -x "$APP_NAME" >/dev/null 2>&1; then
      echo "✗ TekTık kapanmadı; açık iletişim kutusunu kapatıp yeniden dene. Kurulum yapılmadı." >&2
      exit 1
    fi
  fi
  rm -rf "$DEST"
  ditto "$APP" "$DEST"
  if [ "$WAS_RUNNING" -eq 1 ]; then
    open "$DEST"
    echo "✓ Kuruldu ve yeniden açıldı."
  else
    echo "✓ Kuruldu. Açmak için:  open \"$DEST\""
  fi
fi
