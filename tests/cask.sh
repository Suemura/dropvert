#!/bin/bash
# Homebrew cask の雛形 (packaging/Casks/dropvert.rb) を実際にインストールするテスト。
#   使い方: ./tests/cask.sh
#
# まだタグが無くても試せるよう、コミット済みの内容 (HEAD) から GitHub と同じ形の
# tarball を作り、一時的な tap に置いた cask の url と sha256 だけを差し替える。
#
# アプリは一時ディレクトリへ入れ、起動しない。利用者の Dropvert.app と設定には
# 触れない。すでに cask で入れている環境では、それを消さないよう何もせずに終わる。
# Homebrew のダウンロードキャッシュには tarball が 1 つ残る。
set -u

here=$(cd "$(dirname "$0")/.." && pwd)
tap="dropvert-test/local"
cask="$tap/dropvert"
# NO_AUTOREMOVE が無いと、brew uninstall のついでに無関係な formula まで消えうる
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_AUTOREMOVE=1

if ! command -v brew >/dev/null 2>&1; then
	echo "Homebrew がありません" >&2
	exit 1
fi
tap_dir=$(brew --repository "$tap") || exit 1
if [ -z "$tap_dir" ] || [ -e "$tap_dir" ]; then
	echo "テスト用の tap がすでにあります。brew untap $tap で消してください" >&2
	exit 1
fi
if [ -e "$(brew --caskroom)/dropvert" ]; then
	echo "dropvert の cask がすでに入っているため、テストできません" >&2
	exit 1
fi

work=$(mktemp -d -t dropvert-cask) || exit 1
[ -n "$work" ] || exit 1
appdir="$work/Applications"
app="$appdir/Dropvert.app"

# trap から呼ぶ (呼ばれない関数と誤検知される)
# shellcheck disable=SC2329
cleanup() {
	if [ -e "$(brew --caskroom)/dropvert" ]; then
		brew uninstall --cask "$cask" >/dev/null 2>&1
	fi
	if [ -e "$tap_dir" ]; then
		# 途中で失敗すると、install が付けた信頼の登録が残る
		brew untrust --cask "$cask" >/dev/null 2>&1
		brew untap "$tap" >/dev/null 2>&1
	fi
	rm -rf "$work"
}
trap cleanup EXIT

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

brew --version | head -1
version=$(head -n 1 "$here/VERSION" | tr -d '[:space:]')
tarball="$work/v$version.tar.gz"
# GitHub の tarball は「リポジトリ名-版」のフォルダに包まれている。ここを省くと、
# cask が build.sh を見つけられない不具合を見逃す。
git -C "$here" archive --format=tar.gz --prefix="dropvert-$version/" -o "$tarball" HEAD || exit 1
sha=$(shasum -a 256 "$tarball" | cut -d ' ' -f 1)

# brew tap-new は使わない (Homebrew の開発者モードが有効になったまま残る)
mkdir -p "$tap_dir/Casks" || exit 1
cp "$here/packaging/Casks/dropvert.rb" "$tap_dir/Casks/dropvert.rb"
# 書き方の検査は、差し替える前の公開する内容に対して行う。
# HOMEBREW_DEVELOPER をこの 1 回だけ付けるのも、開発者モードを残さないため
HOMEBREW_DEVELOPER=1 brew style "$tap_dir/Casks/dropvert.rb"
check "0" "$?" "brew style"

sed -e "s|^  url .*|  url \"file://$tarball\"|" -e "s|^  sha256 .*|  sha256 \"$sha\"|" \
	"$here/packaging/Casks/dropvert.rb" >"$tap_dir/Casks/dropvert.rb"
check "2" "$(grep -cF -e "file://$tarball" -e "\"$sha\"" "$tap_dir/Casks/dropvert.rb")" \
	"(前提) url と sha256 の差し替え"

brew install --cask --appdir="$appdir" "$cask" >"$work/install.log" 2>&1
status=$?
cat "$work/install.log"
check "0" "$status" "brew install --cask"
if [ "$status" -ne 0 ]; then
	exit 1
fi
check "" "$(grep -iE 'deprecated|disabled' "$work/install.log")" "非推奨の書き方が無い"

codesign --verify --deep --strict "$app"
check "0" "$?" "アプリの署名"
check "$version" \
	"$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")" \
	"アプリの版"
# 検疫属性が付いていると、公証の無いアプリは Gatekeeper に止められる
attrs=$(/usr/bin/xattr -r "$app")
check "0" "$?" "(前提) 拡張属性の読み取り"
check "" "$(printf '%s\n' "$attrs" | grep com.apple.quarantine)" "検疫属性が無い"
"$here/tests/bundle.sh" "$app" >"$work/bundle.log" 2>&1
status=$?
grep -v '^PASS' "$work/bundle.log"
check "0" "$status" "入れたアプリで変換できる (tests/bundle.sh)"

brew uninstall --cask "$cask"
check "0" "$?" "brew uninstall --cask"
[ ! -e "$app" ]
check "0" "$?" "アプリが消えている"
brew untap "$tap" >/dev/null 2>&1
[ ! -e "$tap_dir" ]
check "0" "$?" "テスト用の tap が消えている"

exit "$fail"
