#!/bin/bash
# Yeni bir TekTık sürümü yayımlar. Kurulu kopyalar bu sürümü görür ve "yüklemek ister misin?" diye sorar.
#
#   Scripts/release.sh 1.1.0                    notları CHANGELOG.md içindeki "## 1.1.0" bölümünden alır
#   Scripts/release.sh 1.1.0 --notes "metin"    notları doğrudan ver
#   Scripts/release.sh 1.1.0 --notes-file DOSYA notları dosyadan al
#   Scripts/release.sh 1.1.0 --dry-run          derle, paketle, sına; GitHub'a ve git geçmişine DOKUNMA
#   Scripts/release.sh 1.1.0 --single-arch      evrensel (Apple silicon + Intel) olmayan pakete izin ver
#   Scripts/release.sh 1.1.0 --new-identity     imza kimliği değişti: yeni kimliği kabul et (herkes elle yeniden kurar)
#
# Yaptıkları, sırayla:
#   1. ön denetimler (temiz çalışma ağacı, GitHub girişi, sürüm numarası gerçekten daha yeni)
#   2. VERSION dosyasını yazar, uygulamayı derler ve yerel kimlikle imzalar
#   3. imzanın önceki sürümlerle AYNI kimlikten geldiğini ve paketin iki işlemci türünde de çalıştığını denetler
#   4. paketi zip'ler ve kurulu bir kopyanın yapacağı doğrulamanın aynısını çalıştırır
#   5. değişikliği işler ve gönderir; ancak ondan sonra etiketler ve GitHub'da sürümü yayımlar
#
# ÖNEMLİ: imzalama kimliği .signing/ klasöründedir ve GitHub'a yüklenmez. O klasör kaybolursa yeni
# sürümler eski kurulumlar tarafından kabul edilmez (kullanıcıların elle yeniden kurması gerekir). Yedekle.
set -euo pipefail

ORIG_PWD="$PWD"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

APP_NAME="TekTik"
IDENTITY_FILE="$ROOT/Resources/release-identity.txt"

die() { echo "✗ $*" >&2; exit 1; }

VERSION=""
NOTES=""
NOTES_FILE=""
DRY_RUN=0
NEW_IDENTITY=0
SINGLE_ARCH=0
USAGE='kullanım: Scripts/release.sh 1.2.3 [--notes "…" | --notes-file DOSYA] [--dry-run] [--single-arch] [--new-identity]'
while [ $# -gt 0 ]; do
  case "$1" in
    --notes) [ $# -ge 2 ] || die "--notes bir metin ister"; NOTES="$2"; shift 2 ;;
    --notes-file) [ $# -ge 2 ] || die "--notes-file bir dosya ister"; NOTES_FILE="$2"; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    --new-identity) NEW_IDENTITY=1; shift ;;
    --single-arch) SINGLE_ARCH=1; shift ;;
    # Baştaki açıklama bloğunu yazdır (ilk açıklama olmayan satıra kadar).
    -h|--help) awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit 0 ;;
    -*) die "bilinmeyen seçenek: $1" ;;
    *) [ -z "$VERSION" ] || die "birden fazla sürüm numarası verildi"; VERSION="$1"; shift ;;
  esac
done
[ -n "$VERSION" ] || die "$USAGE"
# Baştaki sıfırlar ve aşırı uzun sayılar yok ("01.2.3", sıralamayı ve uygulamanın karşılaştırmasını şaşırtırdı).
PART='(0|[1-9][0-9]{0,8})'
[[ "$VERSION" =~ ^$PART\.$PART\.$PART$ ]] || die "sürüm numarası 1.2.3 biçiminde olmalı: '$VERSION'"
TAG="v$VERSION"
# Göreli not dosyası, betiğin çağrıldığı klasöre göredir (depo köküne göre değil).
case "$NOTES_FILE" in /*|"") ;; *) NOTES_FILE="$ORIG_PWD/$NOTES_FILE" ;; esac

# ── 1. Ön denetimler ──────────────────────────────────────────────────────────────────────────────
command -v gh >/dev/null 2>&1 || die "GitHub komut satırı aracı (gh) kurulu değil:  brew install gh"
git rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "burası bir git deposu değil"
REPO="$(gh repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null)" || die "GitHub deposu bulunamadı (gh auth login / git remote?)"
git rev-parse -q --verify HEAD >/dev/null || die "bu depoda henüz hiç işleme yok. Önce kodu işle:  git add -A && git commit -m \"İlk sürüm\""
START_HEAD="$(git rev-parse HEAD)"
BRANCH="$(git rev-parse --abbrev-ref HEAD)"
[ "$BRANCH" != "HEAD" ] || die "bir dalın üzerinde değilsin (detached HEAD). Önce bir dala geç:  git switch main"
# İmzalama kimliğinin bir kopyası proje klasöründe duruyorsa hiçbir şey yapma: yanlışlıkla işlenip herkese
# açık depoya giderse, onu alan herkes kurulu kopyaların kabul edeceği güncellemeler imzalayabilir.
[ -z "$(git ls-files -- .signing | head -1)" ] \
  || die ".signing/ klasörü git tarafından İZLENİYOR. Bu, imzalama kimliğinin depoya girdiği anlamına gelir; yayımlama. (git rm -r --cached .signing — daha önce gönderildiyse kimlik artık gizli sayılmaz.)"
# İzlenen, izlenmeyen ve yok sayılan bütün dosyalara bakılır (adlar ham hâliyle, tırnaklanmadan).
SECRETS="$(git ls-files -z --cached --others | tr '\0' '\n' | grep -v -E '^(\.signing|\.build)/' \
  | grep -iE '(^|/)[^/]*signing[^/]*\.(zip|tar|tgz|gz|bz2|xz|7z|dmg|sparseimage)$|(^|/)[^/]*signing[^/]*\.sparsebundle(/|$)|\.(keychain|keychain-db|p12|pfx|pem|key)$' \
  | head -20 || true)"
[ -z "$SECRETS" ] || die "proje klasöründe imzalama kimliğine benzeyen dosyalar var; depo klasörünün DIŞINA taşı:
$SECRETS"
# CHANGELOG.md dışında işlenmemiş değişiklik olmamalı (notları yazıp doğrudan yayımlayabilesin diye o serbest).
DIRTY="$(git status --porcelain | grep -v '^.. CHANGELOG\.md$' || true)"
[ -z "$DIRTY" ] || die "işlenmemiş değişiklikler var. Bunları işle ya da kaldır, sonra yeniden dene:
$DIRTY"

# Uygulamanın güncellemeleri aradığı depo ile yayımladığımız depo aynı olmalı.
EMBEDDED_REPO="$(sed -n 's/^UPDATE_REPO="\${TEKTIK_UPDATE_REPO-\(.*\)}"$/\1/p' Scripts/build-app.sh)"
[ "$(printf '%s' "$EMBEDDED_REPO" | tr '[:upper:]' '[:lower:]')" = "$(printf '%s' "$REPO" | tr '[:upper:]' '[:lower:]')" ] \
  || die "uygulama '$EMBEDDED_REPO' deposunu izliyor ama bu depo '$REPO'. Scripts/build-app.sh içindeki UPDATE_REPO'yu düzelt."

# Sürüm, şimdiye dek yayımlananların hepsinden yeni olmalı.
newer_than() {  # $1 > $2 ?
  [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -t. -k1,1n -k2,2n -k3,3n | tail -1)" = "$1" ]
}
git fetch --tags --quiet origin 2>/dev/null || true
# Uzak dal bizden ilerideyse (ör. GitHub'da elle yapılmış bir düzenleme) gönderim reddedilir; bunu etiket
# atmadan ÖNCE fark et.
if git rev-parse -q --verify "refs/remotes/origin/$BRANCH" >/dev/null; then
  git merge-base --is-ancestor "refs/remotes/origin/$BRANCH" HEAD \
    || die "GitHub'daki '$BRANCH' dalında sende olmayan işlemeler var. Önce al:  git pull --rebase origin $BRANCH"
fi
RELEASED=0
gh release view "$TAG" >/dev/null 2>&1 && RELEASED=1
[ "$RELEASED" -eq 0 ] || die "GitHub'da $TAG sürümü zaten var"
# Yarım kalmış bir yayın (etiket atıldı ama GitHub'da sürüm yok) kaldığı yerden sürdürülür.
RESUME=0
TAG_COMMIT="$(git rev-parse -q --verify "refs/tags/$TAG^{commit}" || true)"
if [ -n "$TAG_COMMIT" ] && [ "$TAG_COMMIT" = "$(git rev-parse HEAD)" ]; then
  # Etiket gerçekten BU sürümün işlemesinde mi? (Elle, yanlış yere atılmış bir etiket yayını başlatmasın.)
  [ "$(git show HEAD:VERSION 2>/dev/null | tr -d '[:space:]')" = "$VERSION" ] \
    || die "$TAG etiketi bu işlemede ama işlemedeki VERSION dosyası $VERSION değil. Etiketi sil ve yeniden dene:  git tag -d $TAG"
  git cat-file -e "HEAD:Resources/release-identity.txt" 2>/dev/null \
    || die "$TAG etiketi bu işlemede ama işlemede Resources/release-identity.txt yok. Etiketi sil ve yeniden dene:  git tag -d $TAG"
  RESUME=1
  echo "▸ $TAG etiketi zaten bu işlemede; yarım kalan yayın sürdürülüyor."
elif [ -n "$TAG_COMMIT" ]; then
  # Etiket var ama başka bir işlemeyi gösteriyor ve yayımlanmamış: eski bir denemeden kalmış.
  if [ -n "$(git ls-remote --tags origin "refs/tags/$TAG" 2>/dev/null)" ]; then
    die "$TAG etiketi GitHub'da var ama bu işlemeyi göstermiyor ve sürümü yayımlanmamış. Başka bir sürüm numarası seç."
  fi
  die "$TAG etiketi yerelde var ama bu işlemeyi göstermiyor (yarım kalmış eski bir denemeden). Sil ve yeniden dene:  git tag -d $TAG"
fi
if [ "$RESUME" -eq 0 ]; then
  LATEST="$(git tag --list 'v[0-9]*' | sed 's/^v//' | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | sort -t. -k1,1n -k2,2n -k3,3n | tail -1 || true)"
  if [ -n "$LATEST" ]; then
    newer_than "$VERSION" "$LATEST" || die "$VERSION, yayımlanmış son sürümden ($LATEST) yeni değil"
  fi
fi

# Sürüm notları: kullanıcı güncelleme sorusunda bunları görür.
WORK="$(mktemp -d)"
OLD_VERSION="$(cat VERSION)"
STAGED=0
IDENTITY_WRITTEN=0
IDENTITY_TRACKED=0
git ls-files --error-unmatch "$IDENTITY_FILE" >/dev/null 2>&1 && IDENTITY_TRACKED=1
cleanup() {
  rm -rf "$WORK"
  # Yayın işlenmeden bittiyse (hata, Ctrl-C, deneme) depoyu başladığı hâle getir ki bir sonraki
  # çalıştırma "işlenmemiş değişiklik var" diye takılmasın. CHANGELOG.md'nin içeriğine dokunulmaz.
  # "İşlendi mi?" sorusunun yanıtı bir bayrak değil, deponun kendisidir (işleme ile bayrak arasında
  # kesilen bir çalıştırma, işlenmiş VERSION dosyasını eskiye çevirmesin).
  if [ "$RESUME" -eq 0 ] && [ "$(git rev-parse -q --verify HEAD 2>/dev/null)" = "$START_HEAD" ]; then
    if [ "$STAGED" -eq 1 ]; then
      for path in VERSION CHANGELOG.md "$IDENTITY_FILE"; do git reset -q -- "$path" 2>/dev/null || true; done
    fi
    if [ -n "$OLD_VERSION" ]; then printf '%s\n' "$OLD_VERSION" > "$ROOT/VERSION"; fi
    if [ "$IDENTITY_WRITTEN" -eq 1 ]; then
      if [ "$IDENTITY_TRACKED" -eq 1 ]; then git checkout -q -- "$IDENTITY_FILE" 2>/dev/null || true; else rm -f "$IDENTITY_FILE"; fi
    fi
  fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM

NOTES_OUT="$WORK/notes.md"
if [ -n "$NOTES" ]; then
  printf '%s\n' "$NOTES" > "$NOTES_OUT"
elif [ -n "$NOTES_FILE" ]; then
  [ -f "$NOTES_FILE" ] || die "not dosyası yok: $NOTES_FILE"
  cp "$NOTES_FILE" "$NOTES_OUT"
elif [ -f CHANGELOG.md ]; then
  # "## 1.2.3" başlığından bir sonraki "## " başlığına kadar olan bölüm.
  awk -v v="$VERSION" '
    /^## / { if (found) exit; split($0, parts, " "); if (parts[2] == v) { found = 1; next } }
    found { print }
  ' CHANGELOG.md | sed -e '/./,$!d' > "$NOTES_OUT"
fi
[ -s "$NOTES_OUT" ] && grep -q '[^[:space:]]' "$NOTES_OUT" \
  || die "sürüm notu yok. CHANGELOG.md içine \"## $VERSION\" bölümü ekle ya da --notes \"…\" ver."

# ── 2. Derle ve imzala ────────────────────────────────────────────────────────────────────────────
echo "▸ TekTık $VERSION hazırlanıyor ($REPO)…"
printf '%s\n' "$VERSION" > VERSION
# Sınama değişkenleri yayına sızmasın; evrensel derleme başarısızsa (bilerek istenmedikçe) dur.
REQUIRE_UNIVERSAL=1
[ "$SINGLE_ARCH" -eq 0 ] || REQUIRE_UNIVERSAL=0
env -u TEKTIK_VERSION -u TEKTIK_DIST -u TEKTIK_UPDATE_REPO -u TEKTIK_TEST_HOOKS \
  TEKTIK_REQUIRE_UNIVERSAL="$REQUIRE_UNIVERSAL" TEKTIK_RELEASE_BUILD=1 "$ROOT/Scripts/build-app.sh"
APP="$ROOT/dist/$APP_NAME.app"
! /usr/libexec/PlistBuddy -c 'Print :TekTikSourceBuild' "$APP/Contents/Info.plist" >/dev/null 2>&1 \
  || die "paket \"kaynaktan derlendi\" işareti taşıyor; yayımlanamaz"
BUILT="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
[ "$BUILT" = "$VERSION" ] || die "derlenen sürüm ($BUILT) istenenle ($VERSION) aynı değil"
# İki işlemci türü de pakette olmalı: tek mimarili bir güncelleme, diğer türdeki Mac'lerde çalışan
# kopyanın yerine açılamayan bir uygulama koyardı (kurulu kopyalar bunu ayrıca reddeder).
ARCHS="$(lipo -archs "$APP/Contents/MacOS/$APP_NAME")"
if [ "$SINGLE_ARCH" -eq 0 ]; then
  case " $ARCHS " in *" arm64 "*) ;; *) die "pakette arm64 yok (bulunan: $ARCHS)" ;; esac
  case " $ARCHS " in *" x86_64 "*) ;; *) die "pakette x86_64 yok (bulunan: $ARCHS). Bilerek tek mimari yayımlamak için: --single-arch" ;; esac
fi

# ── 3. İmza kimliği önceki sürümlerle aynı mı? ───────────────────────────────────────────────────
REQUIREMENT="$(codesign -d -r- "$APP" 2>&1 | sed -n 's/^designated => //p')"
# Kalıcı kimlikte gereksinim bir sertifika özetine bağlanır (konuya göre "leaf" ya da "root");
# geçici (ad-hoc) imzada yalnızca o derlemenin özeti (cdhash) vardır.
case "$REQUIREMENT" in
  *cdhash*) die "paket geçici (ad-hoc) imzalı. Geçici imzalı sürüm yayımlanamaz: kurulu kopyalar onu kabul etmez." ;;
  *"certificate leaf = H\""*|*"certificate root = H\""*) ;;
  *) die "paket kalıcı bir kimlikle imzalanmamış (gereksinim: $REQUIREMENT). Geçici imzalı sürüm yayımlanamaz: kurulu kopyalar onu kabul etmez." ;;
esac
if [ -f "$IDENTITY_FILE" ] && [ "$NEW_IDENTITY" -eq 0 ]; then
  EXPECTED="$(grep -v '^#' "$IDENTITY_FILE" | sed -e '/^[[:space:]]*$/d' | head -1)"
  if [ "$REQUIREMENT" != "$EXPECTED" ]; then
    echo "✗ Bu derleme, önceki sürümlerden FARKLI bir kimlikle imzalanmış." >&2
    echo "    beklenen: $EXPECTED" >&2
    echo "    bulunan:  $REQUIREMENT" >&2
    echo "  Kurulu kopyalar bu güncellemeyi reddeder ve verilen izin de geçersiz kalır." >&2
    echo "  .signing/ klasörünü yedekten geri yükle. Kimlik gerçekten kaybolduysa ve yeni kimlikle" >&2
    echo "  devam etmek istiyorsan (herkes elle yeniden kuracak):  --new-identity" >&2
    exit 1
  fi
fi
# (İlk yayında ya da --new-identity ile kimlik dosyası, paket sınandıktan sonra, işlemeden hemen önce yazılır.)

# ── 4. Paketle ve kurulu bir kopyanın gözüyle sına ───────────────────────────────────────────────
ZIP="$ROOT/dist/$APP_NAME-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --keepParent --norsrc --noextattr --noqtn --noacl "$APP" "$ZIP"
echo "▸ Paket sınanıyor (kurulu bir TekTık'ın yapacağı doğrulamanın aynısı)…"
"$APP/Contents/MacOS/$APP_NAME" --verify-update "$ZIP" --expect-version "$VERSION" > "$WORK/verify.json" \
  || { cat "$WORK/verify.json" >&2; die "paket doğrulamadan geçmedi; yayımlanmadı"; }
SIZE="$(stat -f %z "$ZIP")"
SHA="$(shasum -a 256 "$ZIP" | cut -d' ' -f1)"
echo "    $(basename "$ZIP")  $SIZE bayt  sha256:$SHA"

if [ "$DRY_RUN" -eq 1 ]; then
  echo "✓ Deneme tamam: paket hazır ve doğrulandı, hiçbir şey yayımlanmadı."
  echo "    $ZIP"
  exit 0
fi

# ── 5. İşle, gönder, etiketle, yayımla ───────────────────────────────────────────────────────────
if [ "$RESUME" -eq 0 ]; then
  if [ ! -f "$IDENTITY_FILE" ] || [ "$NEW_IDENTITY" -eq 1 ]; then
    IDENTITY_WRITTEN=1
    {
      echo "# TekTık sürümlerinin imza gereksinimi. Kurulu kopyalar yalnızca bunu karşılayan güncellemeleri kurar."
      echo "# Scripts/release.sh her yayından önce yeni derlemeyi bununla karşılaştırır."
      echo "$REQUIREMENT"
    } > "$IDENTITY_FILE"
  fi
  STAGED=1
  git add VERSION "$IDENTITY_FILE"
  if [ -f CHANGELOG.md ]; then git add CHANGELOG.md; fi
  if ! git diff --cached --quiet; then
    git commit --quiet -m "Sürüm $VERSION"
  fi
fi
# Önce dal gönderilir; etiket ancak gönderim başarılıysa atılır. Böylece reddedilen bir gönderim geride
# yanlış işlemeyi gösteren bir etiket bırakmaz (yeniden çalıştırmak yeterlidir).
git push --quiet origin "$BRANCH" \
  || die "dal gönderilemedi. Sürüm işlendi ama etiketlenmedi; sorunu giderip betiği yeniden çalıştır."
if [ "$RESUME" -eq 0 ]; then git tag -a "$TAG" -m "TekTık $VERSION"; fi
git push --quiet origin "$TAG" \
  || die "etiket gönderilemedi; betiği yeniden çalıştır (yarım kalan yayın sürdürülür)."
gh release create "$TAG" "$ZIP" --title "TekTık $VERSION" --notes-file "$NOTES_OUT" --verify-tag --latest \
  || die "GitHub'da sürüm oluşturulamadı; betiği yeniden çalıştır (yarım kalan yayın sürdürülür)."
echo "✓ TekTık $VERSION yayımlandı: $(gh release view "$TAG" --json url --jq .url)"
echo "  Kurulu kopyalar bir gün içinde (ya da Ayarlar › Hakkında › Şimdi Denetle ile hemen) bu sürümü önerir."
