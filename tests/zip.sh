#!/bin/bash
# リリースで配る zip のテスト。
#   使い方: ./tests/zip.sh <Dropvert.zip のパス>
#
# ダウンロードしたときと同じ検疫属性を付け、Finder と同じ「アーカイブユーティリティ」で
# 展開したアプリを調べる。アプリは起動しない。初回の警告と「このまま開く」は自動では
# 確かめられない (docs/manual-testing.md 参照)。
set -u

here=$(cd "$(dirname "$0")/.." && pwd)
zip="${1:-}"
if [ ! -s "$zip" ]; then
	echo "zip がありません: $zip" >&2
	exit 1
fi

work=$(mktemp -d -t dropvert-zip) || exit 1
[ -n "$work" ] || exit 1
trap 'rm -rf "$work"' EXIT

fail=0
check() {
	# <期待> <実際> <説明>
	if [ "$1" = "$2" ]; then
		printf 'PASS  %s\n' "$3"
	else
		printf 'FAIL  %s: 期待 [%s] / 実際 [%s]\n' "$3" "$1" "$2"
		fail=1
	fi
}

check "" "$(unzip -Z1 "$zip" | grep -v '^Dropvert\.app/')" "zip の中身は Dropvert.app だけ"
check "" "$(unzip -Z1 "$zip" | grep -E '(^|/)\._|__MACOSX')" "余分なファイルが無い"

cp "$zip" "$work/Dropvert.zip"
quarantine="0083;$(printf %x "$(date +%s)");Safari;$(uuidgen)"
/usr/bin/xattr -w com.apple.quarantine "$quarantine" "$work/Dropvert.zip"
app="$work/Dropvert.app"
open -a "Archive Utility" "$work/Dropvert.zip"
# 展開が終わるまで別の名前で作られ、最後に改名される
for ((i = 0; i < 60; i++)); do
	[ -d "$app" ] && break
	sleep 1
done
if [ ! -d "$app" ]; then
	echo "FAIL  zip を展開できません" >&2
	exit 1
fi
check "0083" "$(/usr/bin/xattr -p com.apple.quarantine "$app/Contents/Resources/webp/cwebp" | cut -c1-4)" \
	"(前提) 検疫属性が中まで写っている"

# 固めるときや展開で署名が壊れていないこと
codesign --verify --deep --strict "$app"
check "0" "$?" "展開したアプリの署名"
check "$(head -n 1 "$here/VERSION" | tr -d '[:space:]')" \
	"$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")" \
	"アプリの版"

# 必要環境 (README.md) の macOS 15 で作られていること。minos はビルドした macOS で決まる
res="$app/Contents/Resources"
for f in "$app/Contents/MacOS/droplet" "$res/Prefs" "$res/Trim" "$res/webp/cwebp" "$res/webp/gif2webp"; do
	minos=$(otool -arch arm64 -l "$f" | awk '$1 == "minos" { print $2; exit }')
	major=${minos%%.*}
	check "1" "$([ -n "$major" ] && [ "$major" -le 15 ] && echo 1)" "${f##*/} は macOS 15 以前に対応 (minos $minos)"
done

# アプリを許可しないまま中のツールを直接動かすと、警告が出て止まりうる。
# 利用者が許可した後の動作を見たいので、属性を外してから変換を試す。
/usr/bin/xattr -dr com.apple.quarantine "$app"
"$here/tests/bundle.sh" "$app" >"$work/bundle.log" 2>&1
status=$?
grep -v '^PASS' "$work/bundle.log"
check "0" "$status" "展開したアプリで変換できる (tests/bundle.sh)"

exit "$fail"
