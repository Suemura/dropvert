#!/bin/bash
# Dropvert.app をビルドする。
#   使い方: ./build.sh [出力先ディレクトリ]   (デフォルト: ~/Applications)
set -euo pipefail

src_dir=$(cd "$(dirname "$0")" && pwd)
dest_dir="${1:-$HOME/Applications}"
app="$dest_dir/Dropvert.app"

# バージョン番号の唯一の出どころ。Homebrew cask の雛形にも同じ値が書いてあり、
# ズレていないことは lint.sh が検査する (CLAUDE.md「ファイル構成と役割」の
# VERSION の項を参照)。plist に書き込むのはここだけなので、形式の検証もここで
# 行う (lint.sh を通さずに手で書き換えられても不正な値が入らないように)。
# 読み込みと検証は既存の .app を消す前に済ませる (壊さずに失敗して終わるため)。
version_file="$src_dir/VERSION"
if [ ! -f "$version_file" ]; then
	echo "VERSION が見つかりません: $version_file" >&2
	exit 1
fi
version=$(head -n 1 "$version_file" | tr -d '[:space:]')
if [[ ! $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
	echo "VERSION が SemVer (x.y.z) ではありません: '$version'" >&2
	exit 1
fi

# Swift 製の同梱物 (設定ウィンドウ Prefs と、余白を測る Trim) を先にコンパイルする。
# 既存のアプリを消す前に済ませておけば、コンパイルに失敗しても手元のアプリを
# 壊さずに終われる。
#
# xcode-select が Xcode を指していてライセンス未同意の場合、/usr/bin/swiftc も
# xcrun も落ちる。Command Line Tools の swiftc は使えるが、xcrun 経由で SDK を
# 解決できないぶん -sdk を明示する必要がある。
swiftc_bin=$(command -v swiftc || true)
swiftc_sdk=()
if [ -z "$swiftc_bin" ] || ! "$swiftc_bin" -version >/dev/null 2>&1; then
	swiftc_bin=/Library/Developer/CommandLineTools/usr/bin/swiftc
	swiftc_sdk=(-sdk /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk)
fi
if [ ! -x "$swiftc_bin" ]; then
	echo "swiftc が見つかりません。xcode-select --install を実行してください" >&2
	exit 1
fi

build_tmp=$(mktemp -d -t dropvert-build)
trap 'rm -rf "$build_tmp"' EXIT

# アイコンも既存のアプリを消す前に用意する。
if [ ! -s "$src_dir/assets/Dropvert.icns" ]; then
	echo "アプリアイコンが見つかりません: $src_dir/assets/Dropvert.icns" >&2
	exit 1
fi
cp "$src_dir/assets/Dropvert.icns" "$build_tmp/Dropvert.icns"

# 対応するのは Apple シリコンだけなので、universal 化はせずネイティブのみ。
# 配列の展開が ${arr[@]+"${arr[@]}"} なのは、bash 3.2 の set -u では
# 空配列の "${arr[@]}" が unbound variable になるため (swiftc がそのまま
# 使える環境では swiftc_sdk が空になる)。
"$swiftc_bin" ${swiftc_sdk[@]+"${swiftc_sdk[@]}"} -O -o "$build_tmp/Prefs" "$src_dir/Prefs.swift"
"$swiftc_bin" ${swiftc_sdk[@]+"${swiftc_sdk[@]}"} -O -o "$build_tmp/Trim" "$src_dir/Trim.swift"

# 同梱する WebP ツール。Google が配布している公式バイナリを使う (Homebrew の
# ものは依存する dylib が多く、ビルドした macOS より古い環境で動かない)。
# Apple シリコン用だけを入れる。
# 版を上げるときは、下の 2 つと THIRD_PARTY_LICENSES.txt を一緒に更新すること。
# 手順は CONTRIBUTING.md「同梱している WebP ツールの更新」を参照。
webp_version="1.6.0"
webp_sha256="bc6bf84cc70f3f8574fba797d1e4a7dea4feebe9fa4be919f202413ea2b3b8f2"
webp_name="libwebp-$webp_version-mac-arm64"
webp_url="https://storage.googleapis.com/downloads.webmproject.org/releases/webp/$webp_name.tar.gz"
webp_archive="$src_dir/.cache/$webp_name.tar.gz"

webp_archive_ok() {
	[ -f "$webp_archive" ] &&
		echo "$webp_sha256  $webp_archive" | shasum -a 256 --check --status
}

if ! webp_archive_ok; then
	echo "WebP ツールを取得しています: $webp_url"
	mkdir -p "$src_dir/.cache"
	# 途中で切れたファイルをキャッシュに残さないよう、別名で受けてから移す
	if ! curl --fail --silent --show-error --location --proto '=https' \
		--connect-timeout 20 --retry 2 -o "$build_tmp/webp.tar.gz" "$webp_url"; then
		echo "WebP ツールを取得できませんでした。ネットワーク接続を確認するか、上の URL のファイルを $src_dir/.cache/ に置いてください" >&2
		exit 1
	fi
	mv -f "$build_tmp/webp.tar.gz" "$webp_archive"
	if ! webp_archive_ok; then
		rm -f "$webp_archive"
		echo "取得した WebP ツールの SHA-256 が一致しません: $webp_url" >&2
		exit 1
	fi
fi
# 展開と署名もここで済ませる。失敗しうる処理を、既存のアプリを消したあとに残さない。
webp_tools="$build_tmp/webp"
mkdir -p "$webp_tools"
tar -xzf "$webp_archive" -C "$webp_tools" --strip-components 2 \
	"$webp_name/bin/cwebp" "$webp_name/bin/gif2webp"
cp "$src_dir/THIRD_PARTY_LICENSES.txt" "$webp_tools/"
# ブラウザで取得したファイルを .cache/ に置いた場合、検疫属性が付いていることがある
xattr -c "$webp_tools/cwebp" "$webp_tools/gif2webp"
codesign --force --sign - "$webp_tools/cwebp"
codesign --force --sign - "$webp_tools/gif2webp"

mkdir -p "$dest_dir"
rm -rf "$app"

osacompile -o "$app" "$src_dir/Dropvert.applescript"

# macOS の Dock / Finder に表示する専用アイコン。
cp "$build_tmp/Dropvert.icns" "$app/Contents/Resources/Dropvert.icns"

# スクリプトを bundle 内 Resources に同梱 (path to resource で参照される)
cp "$src_dir/convert.sh" "$app/Contents/Resources/convert.sh"
chmod +x "$app/Contents/Resources/convert.sh"
cp "$src_dir/run.sh" "$app/Contents/Resources/run.sh"
chmod +x "$app/Contents/Resources/run.sh"
cp "$src_dir/trash.js" "$app/Contents/Resources/trash.js"
cp "$build_tmp/Prefs" "$app/Contents/Resources/Prefs"
chmod +x "$app/Contents/Resources/Prefs"
# Trim は convert.sh が自分と同じディレクトリから探すので、必ず並べて置く
cp "$build_tmp/Trim" "$app/Contents/Resources/Trim"
chmod +x "$app/Contents/Resources/Trim"

# 専用のディレクトリに置く。droplet がここを PATH の先頭に足すので、
# 他のファイル (convert.sh など) がコマンドとして見えないようにするため。
cp -R "$webp_tools" "$app/Contents/Resources/webp"

plist="$app/Contents/Info.plist"

/usr/libexec/PlistBuddy -c "Set :CFBundleIconFile Dropvert.icns" "$plist" 2>/dev/null ||
	/usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string Dropvert.icns" "$plist"
# macOS 26 の osacompile は既定のアイコンを Assets.car にも入れ、CFBundleIconName で
# 指す。こちらが CFBundleIconFile より優先されるので、両方消す (古い macOS には無い)。
rm -f "$app/Contents/Resources/Assets.car"
/usr/libexec/PlistBuddy -c "Delete :CFBundleIconName" "$plist" 2>/dev/null || true

# 設定の保存先ドメインになる bundle identifier。osacompile の既定
# (com.apple.ScriptEditor.id.Dropvert) は他の Script Editor 製アプリと衝突しうるため明示する。
# Dropvert.applescript の property prefsDomain と必ず一致させること。
bundle_id="io.github.suemura.dropvert"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $bundle_id" "$plist" 2>/dev/null ||
	/usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string $bundle_id" "$plist"

# 画像ファイルのドロップを受け付けるよう宣言
/usr/libexec/PlistBuddy -c "Add :CFBundleDocumentTypes array" "$plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :CFBundleDocumentTypes:0 dict" "$plist"
/usr/libexec/PlistBuddy -c "Add :CFBundleDocumentTypes:0:CFBundleTypeName string 'Image'" "$plist"
/usr/libexec/PlistBuddy -c "Add :CFBundleDocumentTypes:0:CFBundleTypeRole string 'Editor'" "$plist"
/usr/libexec/PlistBuddy -c "Add :CFBundleDocumentTypes:0:LSHandlerRank string 'Alternate'" "$plist"
/usr/libexec/PlistBuddy -c "Add :CFBundleDocumentTypes:0:LSItemContentTypes array" "$plist"
/usr/libexec/PlistBuddy -c "Add :CFBundleDocumentTypes:0:LSItemContentTypes:0 string 'public.image'" "$plist"

# バージョン。osacompile の Info.plist はどちらのキーも持たないので Add 側に落ちる。
# 表示用 (CFBundleShortVersionString) とビルド番号 (CFBundleVersion) を分けても
# 管理する値が 2 つになるだけなので、同じ値を入れる。
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" "$plist" 2>/dev/null ||
	/usr/libexec/PlistBuddy -c "Add :CFBundleShortVersionString string $version" "$plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $version" "$plist" 2>/dev/null ||
	/usr/libexec/PlistBuddy -c "Add :CFBundleVersion string $version" "$plist"

# ダウンロードしたソースには検疫属性が付いていて (Homebrew の cask も同じ)、cp が
# それも写す。手元で作ったアプリには要らないので外す。cp -X では外れない (実測)。
# 署名を壊さないよう、必ず署名より前に行う。
/usr/bin/xattr -cr "$app"

# Swift 製のバイナリを先に ad-hoc 署名する。swiftc が付ける linker-signed 署名の
# ままにせず、扱いを明示的にしておく。bundle の署名より必ず前に行うこと (後から
# 中身を書き換えると bundle の署名が壊れる)。
codesign --force --sign - "$app/Contents/Resources/Prefs"
codesign --force --sign - "$app/Contents/Resources/Trim"

# Info.plist と Resources を書き換えると osacompile が付けた ad-hoc 署名が壊れる。
# 署名が壊れたアプリは macOS から不正扱いされるため、必ず再署名する。
codesign --force --sign - "$app"

if ! codesign --verify --deep --strict "$app" 2>/dev/null; then
	echo "警告: 署名の検証に失敗しました" >&2
	exit 1
fi

touch "$app"
echo "ビルド完了: $app (v$version)"
