#!/bin/bash
# convert.sh (1 ファイルの変換) と run.sh (並列実行と結果の集約) の自動テスト。
#   使い方: ./tests/run.sh
#   DROPVERT_TEST_KEEP=1 を付けると失敗の調査用に作業ディレクトリを残す。
#
# 素材も出力もすべて mktemp -d した作業ディレクトリの中だけに作る。
# 利用者の実ファイルは絶対に触らない (変換に成功した元ファイルは、アプリ経由なら
# ゴミ箱へ移動される。テストが実ファイルを掴むと取り返しがつかない)。
#
# ケースは層ごとに 2 つの節に分かれている (convert.sh 層 / run.sh 層)。
# AppleScript 層や trash.js 層を足してさらに大きくなるようなら、
# そのときにファイルの分割を考えること。
set -u

repo=$(cd "$(dirname "$0")/.." && pwd)
conv="$repo/convert.sh"
# shellcheck source=quad.sh
. "$repo/tests/quad.sh"

# 変換に要るコマンドが無ければ、テストだけ緑になる余地を作らずに落とす。
# 複数の名前をまとめて command -v に渡さないこと。macOS の bash 3.2 は
# 「どれか 1 つでも見つかれば 0」を返す。
for tool in sips cwebp gif2webp webpmux; do
	if ! command -v "$tool" >/dev/null 2>&1; then
		echo "テストに必要なコマンドがありません: $tool (brew install webp)" >&2
		exit 1
	fi
done

work=$(mktemp -d -t dropvert-test) || exit 1
# 空のまま進むと、この下の "$work/assets" が /assets になってしまう
[ -n "$work" ] || exit 1
cleanup() {
	[ -n "$work" ] || return 0
	# 書き込み権限のテストで 555 にしたディレクトリも消せるようにする
	chmod -R u+w "$work" 2>/dev/null
	if [ "${DROPVERT_TEST_KEEP:-0}" = "1" ]; then
		echo "作業ディレクトリを残しました: $work"
	else
		rm -rf "$work"
	fi
	return 0
}
trap cleanup EXIT

# ---------------------------------------------------------------- 素材

# 1 枚の PNG を起点に、sips で各形式へ派生させる (heic / tiff / gif / jpeg は
# どれも sips が書き出せる)。240px に落とすのは、並列テストで 60 回変換しても
# 数秒で終わるようにするため。
assets="$work/assets"
mkdir -p "$assets"
base="$assets/base.png"
p3profile="/System/Library/ColorSync/Profiles/Display P3.icc"

wallpaper=/System/Library/CoreServices/DefaultDesktop.heic
if [ -f "$wallpaper" ]; then
	sips -s format png -Z 240 "$wallpaper" --out "$base" >/dev/null 2>&1 || true
fi
if [ ! -s "$base" ]; then
	found=$(find /System/Library/Wallpapers -type f -name '*.heic' 2>/dev/null | head -1)
	if [ -n "$found" ]; then
		sips -s format png -Z 240 "$found" --out "$base" >/dev/null 2>&1 || true
	fi
fi
if [ ! -s "$base" ]; then
	# 最終手段。8x8 の PNG (メタデータなし) を埋め込んである。標準の壁紙が
	# 見つからない環境でもテストを走らせるため。
	seed='iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAIAAABLbSncAAAAVUlEQVR42g3JMQHAMAgAMJRUCUpQwjkVKEEJipYjVyLii0dSNMNyxPMkRTMsR6QnKZphOaI8SdEMyxHtSYpmWI4YT1I0w3LEepKiGZYjzpMUzbDcfT+z3FSBJ+XiEgAAAABJRU5ErkJggg=='
	printf '%s' "$seed" | base64 -D >"$assets/seed.png" 2>/dev/null
	sips -s format png -z 135 240 "$assets/seed.png" --out "$base" >/dev/null 2>&1 || true
fi
if [ ! -s "$base" ]; then
	echo "テスト素材を作れませんでした" >&2
	exit 1
fi

# 派生素材。1 つでも作れなければ、素材が欠けたまま緑になるので落とす。
make_asset() {
	# <出力パス> <sips の format>
	sips -s format "$2" "$base" --out "$1" >/dev/null 2>&1
	if [ ! -s "$1" ]; then
		echo "テスト素材を作れませんでした: $1" >&2
		exit 1
	fi
}
# 広色域の素材。ICC プロファイルを引き継げているかを見るのに使う。
if [ -f "$p3profile" ]; then
	sips -m "$p3profile" "$base" --out "$assets/p3.png" >/dev/null 2>&1 || true
	if [ -s "$assets/p3.png" ]; then
		sips -s format tiff "$assets/p3.png" --out "$assets/p3.tiff" >/dev/null 2>&1 || true
	fi
fi

make_asset "$assets/base.jpg" jpeg
make_asset "$assets/base.tiff" tiff
make_asset "$assets/base.gif" gif
make_asset "$assets/base.heic" heic
if ! cwebp -quiet -q 85 "$base" -o "$assets/base.webp" 2>/dev/null || [ ! -s "$assets/base.webp" ]; then
	echo "テスト素材を作れませんでした: base.webp" >&2
	exit 1
fi
# アニメーション WebP。同じコマ 2 枚でよい (見たいのは VP8X のフラグだけ)。
if ! webpmux -frame "$assets/base.webp" +100 -frame "$assets/base.webp" +100 \
	-o "$assets/anim.webp" >/dev/null 2>&1 || [ ! -s "$assets/anim.webp" ]; then
	echo "テスト素材を作れませんでした: anim.webp" >&2
	exit 1
fi

# 途中で切る素材は、詰め物の無いものから作る
mkdir -p "$assets/raw"
cp "$assets"/base.* "$assets/raw/"
for asset in base.png base.jpg base.gif p3.png; do
	[ -f "$assets/$asset" ] && pad_file "$assets/$asset"
done

# ---------------------------------------------------------------- 判定

passes=0
fails=0
case_name=""
case_dir=""
case_failed=0

# ケースの失敗を記録する。1 ケースに複数あっても数えるのは 1 回。
bad() {
	if [ "$case_failed" -eq 0 ]; then
		printf 'FAIL  %s\n' "$case_name"
	fi
	case_failed=1
	printf '      %s\n' "$1"
}

assert_eq() {
	# <期待> <実際> <説明>
	[ "$1" = "$2" ] && return 0
	bad "$3: 期待 [$1] / 実際 [$2]"
}

assert_prefix() {
	# <期待する接頭辞> <実際> <説明>
	case "$2" in
	"$1"*) return 0 ;;
	esac
	bad "$3: [$1] で始まるはずが [$2]"
}

# 拡張子ではなく中身を見る。壊れた出力を「成功」と数えないため。
assert_image() {
	# <パス> <期待する形式>
	if [ ! -f "$1" ]; then
		bad "出力が無い: $1"
		return 0
	fi
	if [ ! -s "$1" ]; then
		bad "出力が 0 バイト: $1"
		return 0
	fi
	local got
	got=$(sips -g format "$1" 2>/dev/null | awk '/format:/ {print $2}')
	[ "$got" = "$2" ] || bad "中身が $2 でない: $1 は [$got]"
	return 0
}

# 残骸が残っていないこと・元ファイルが消えていないことを 1 本で見る。
assert_dir_exactly() {
	# <ディレクトリ> <期待するファイル名...>
	local dir=$1
	shift
	local want got entry names
	want=$(printf '%s\n' "$@" | sort)
	# ls ではなく glob で集める。名前に空白や絵文字が入っても壊れない。
	names=""
	for entry in "$dir"/* "$dir"/.[!.]*; do
		[ -e "$entry" ] || continue
		names="$names${entry##*/}
"
	done
	got=$(printf '%s' "$names" | sort)
	if [ "$want" != "$got" ]; then
		bad "ディレクトリの中身が違う: $dir"
		bad "  期待: $(printf '%s' "$want" | tr '\n' ' ')"
		bad "  実際: $(printf '%s' "$got" | tr '\n' ' ')"
	fi
	return 0
}

# ------------------------------------------------ run.sh 層のためのヘルパ

# run.sh のサマリ行のタグ。ここに無いものが stdout に出たら契約違反。
summary_tags='TMP|CONVERTED|KEPT|LARGER|SKIPPED|UNPROCESSED|BYTES|LIST|RENAME|ERRLOG|FAIL'

# ディレクトリ直下のファイル数。ls -l | wc -l と違って
# ディレクトリが無い場合も 0 を返す。
count_files() {
	# <ディレクトリ>
	local entry n=0
	for entry in "$1"/*; do
		[ -e "$entry" ] || continue
		n=$((n + 1))
	done
	printf '%s' "$n"
}

mklist() {
	# <出力先> <パス...> — 1 行 1 パスの入力リストを書く
	local out=$1
	shift
	printf '%s\n' "$@" >"$out"
	return 0
}

# サマリ行から値を取り出す。<KEY> の行が無ければ空を返す。
sum() {
	# <run.sh の stdout> <KEY>
	awk -F'\t' -v k="$2" '$1 == k {print $2; exit}' "$1"
}

sum_lines() {
	# <run.sh の stdout> <KEY> — その KEY の行数
	awk -F'\t' -v k="$2" '$1 == k {n++} END {print n + 0}' "$1"
}

# サマリ行以外が混ざっていないこと。convert.sh の出力や
# シェルのエラーが漏れると、呼び出し側のパースが狂う。
assert_summary_only() {
	# <run.sh の stdout>
	local strays
	strays=$(grep -vcE "^($summary_tags)"$'\t' "$1" || true)
	if [ "$strays" != "0" ]; then
		bad "サマリ以外の行が stdout に混ざっている: $1"
		bad "  $(grep -vE "^($summary_tags)"$'\t' "$1" | head -3 | tr '\n' ' ')"
	fi
	return 0
}

# NUL 区切りのファイル (LIST / RENAME の中身) を並べ替えた 1 つの文字列にする。
# ディレクトリが違うもの同士を比べたいときは basename だけにする。
# 並び順は LC_ALL=C で固定する。ロケールによって日本語や絵文字の
# 位置が変わると、期待値が環境依存になる。
nul_paths() {
	# <NUL 区切りのファイル> [basename]
	# 行そのものが出ない退行だと空のパスで呼ばれる。エラーで失敗の
	# メッセージを汚さないよう、その場合は空を返す。
	[ -n "${1:-}" ] && [ -f "$1" ] || return 0
	if [ "${2:-}" = "basename" ]; then
		tr '\0' '\n' <"$1" | sed 's|.*/||' | LC_ALL=C sort | tr '\n' ' '
	else
		tr '\0' '\n' <"$1" | LC_ALL=C sort | tr '\n' ' '
	fi
}

# NUL 区切りのファイルを並び順のまま改行区切りにする。RENAME のように
# 「ペアで並ぶ」ことに意味があるときは、こちらで中身を見る。
nul_lines() {
	# <NUL 区切りのファイル>
	[ -n "${1:-}" ] && [ -f "$1" ] || return 0
	tr '\0' '\n' <"$1" | sed '/^$/d'
}

# 余白トリムが効く状態を作る。convert.sh は自分と同じディレクトリの Trim を
# 見るので、コピーと、矩形と「切れていない」を返すだけのスタブを 1 つのディレクトリに揃える。
# run.sh も同じ場所に置けば $here/convert.sh がこのコピーを指す。
make_trim_sandbox() {
	# <ディレクトリ> — convert.sh (と run.sh) のコピー + Trim スタブを置く
	mkdir -p "$1"
	cp "$conv" "$1/convert.sh"
	cp "$repo/run.sh" "$1/run.sh"
	cat >"$1/Trim" <<'STUB'
#!/bin/sh
case "$1" in
--inspect) echo "1 OK" ;;
--transparent) echo "OPAQUE" ;;
*) echo "10 10 200 100 240 135" ;;
esac
STUB
	chmod +x "$1/Trim"
	return 0
}

# 外部コマンドの失敗を再現するスタブ。PATH の先頭に置いて使う。
#   nonzero : 読める出力を書いたうえで異常終了する。終了コードを見ていないと
#             気づけない (壊れた出力にすると、中身の検証だけで落ちてしまう)
#   garbage : 壊れた出力を書いて正常終了する。中身を見ていないと気づけない
# 出力先は -o / --out の次の引数。それが無い呼び出し (sips -g など) は本物に渡す。
make_encoder_stub() {
	# <ディレクトリ> <コマンド名> <nonzero|garbage>
	local real action
	real=$(command -v "$2")
	# $a はスタブの中で展開される。ここで展開させない。
	# shellcheck disable=SC2016
	action='echo "broken output" >"$a"; exit 0'
	[ "$3" = "nonzero" ] && action="\"$real\" \"\$@\"; exit 1"
	mkdir -p "$1"
	cat >"$1/$2" <<STUB
#!/bin/bash
prev=""
for a in "\$@"; do
	case "\$prev" in -o | --out) $action ;; esac
	prev=\$a
done
exec "$real" "\$@"
STUB
	chmod +x "$1/$2"
}

# ケース専用のディレクトリに素材を置く。ケース同士が混ざらず、
# そのディレクトリを丸ごと見れば残骸の有無が分かる。
setup() {
	# <素材のファイル名...> — assets から case_dir へコピーする
	mkdir -p "$case_dir"
	local a
	for a in "$@"; do
		cp "$assets/$a" "$case_dir/$a"
	done
	return 0
}

# ---------------------------------------------------------------- ケース

case_png_to_webp() {
	setup base.png
	out=$("$conv" "$case_dir/base.png" 85)
	assert_eq "$case_dir/base.webp" "$out" "出力パス"
	assert_image "$case_dir/base.webp" webp
	assert_dir_exactly "$case_dir" base.png base.webp
}

# 白黒の細かい点を並べた 64x64 の PNG を作る。画質 85 では元より大きくなり、可逆なら
# 元より小さくなる。
make_dots() {
	# <出力パス>
	base64 -D >"$1" <<'PNG'
iVBORw0KGgoAAAANSUhEUgAAAEAAAABAAQAAAACCEkxzAAACS0lEQVR42gFAAr/9AJzWmf/xMSDYAMeMEZAZceCdBPTzgg8RWZTP
BAAdKOnyZPehA/7//zKfDB0SA8nxo8jQFULzAruV5jz8YiXFAq0gxRYgDvOwAfBj68o48ULRBOnPhOgUGixZACv1RMlvN8EZAwn5
KgPJHB/bA2cimRIWwalGA/Efre4eqx/SAlUr8xTW6d09A9r28AFIGXv9AA/hnsnm/lUEAwr9Zlm9ROvlA7Xp+RzYHA8IAA/GMMMS
AqW4BKDqTyMjFiXkA8PBOD7rhqswBHBOrSUHq+f2BPlJmkzM9OYqBOedGe4jhsDSAgCz8cwW2CexBBKi3SEHXlYiANP/Dhgf42rB
AIwGzee4Je/FAvvoOrczO/RlAQYjDtg0Ijw3AKvtlFXVOW/9AwmcDd8GMrIfAGDVz+ncVRwdAL0mgYr/NBLOAukPKsaY3Xa5AuLs
QBYUmNoxAgTsV3L48T9dBMbMpToBvPPRATwb5z8ISo/AAPwX4p5LAdFKAjj6NkAOQBFbAXnLFgfQXMCkAdSaC5CY1jHfAgCMF4cD
zNqLBBwSU8xCwQ4JAXEvFv/5KtdeA/kis78nZv1NA7831EstJpY+At4/69oP5ctsBOgjl08c8t/bA7dE2q4S92MqAVD91dy/IQPx
AUUX8hqu/3TmAk7fgu7lr/oqAmgE5fqiBOmCAMr5Kg8ExccNAuFguTeaa9BYAtxQhpK21udJAII11JbSTeXsAaEFLvgLueX+BOvL
JIQbO6mpAZUi0U2njMa1A/YOCJLB3jIK3yYHqAdl4UMAAAAASUVORK5CYII=
PNG
	[ -s "$1" ]
}

# 可逆で書かれた WebP か (可逆の画素は VP8L チャンクに入る)
is_lossless_webp() {
	[ -s "$1" ] && LC_ALL=C grep -q VP8L "$1"
}

# PNG を WebP にするとき、可逆のほうが小さければ可逆で書き出すこと
case_png_prefers_smaller_lossless() {
	local in="$case_dir/in" n out
	mkdir -p "$in" "$case_dir/tmp"
	make_dots "$in/a.png"
	out=$(TMPDIR="$case_dir/tmp" "$conv" "$in/a.png" 85)
	assert_eq "$in/a.webp" "$out" "出力パス"
	is_lossless_webp "$in/a.webp" || bad "可逆のほうが小さいのに使っていない"
	assert_eq "0" "$(count_files "$case_dir/tmp")" "一時ディレクトリの残り"
	rm -f "$in/a.webp"

	# 余白の切り出しは可逆の側にも効くこと
	make_orientation_sandbox "$case_dir/bin" 1 "4 4 40 48 64 64"
	out=$("$case_dir/bin/convert.sh" "$in/a.png" 85 webp 1)
	is_lossless_webp "$out" || bad "余白あり: 可逆を使っていない"
	assert_eq "40 48" "$(sips -g pixelWidth -g pixelHeight "$out" 2>/dev/null |
		awk '/pixel/ {printf "%s%s", s, $2; s = " "}')" "余白あり: 寸法"
	rm -f "$in/a.webp"

	# 向きの補正が重なっても、回したあとの画像を可逆にすること
	make_orientation_sandbox "$case_dir/bin" 6 "4 4 40 48 64 64"
	out=$("$case_dir/bin/convert.sh" "$in/a.png" 85 webp 1)
	is_lossless_webp "$out" || bad "向き 6: 可逆を使っていない"
	assert_eq "48 40" "$(sips -g pixelWidth -g pixelHeight "$out" 2>/dev/null |
		awk '/pixel/ {printf "%s%s", s, $2; s = " "}')" "向き 6: 寸法"
	rm -f "$in/a.webp"

	# 画質 N で大きく縮む画像 (写真など) では試さない
	cp "$in/a.png" "$in/b.png"
	pad_file "$in/b.png"
	assert_eq "$in/b.webp" "$("$conv" "$in/b.png" 85)" "大きく縮む画像"
	! is_lossless_webp "$in/b.webp" || bad "大きく縮む画像: 可逆を試している"

	# JPEG は対象外。向きを直すと中間ファイルが PNG になるが、それでも試さない
	sips -s format jpeg "$in/a.png" --out "$in/c.jpg" >/dev/null 2>&1
	head -c 20000 /dev/zero >>"$in/c.jpg"
	for n in 1 6; do
		make_orientation_sandbox "$case_dir/bin" "$n"
		assert_eq "$in/c.webp" "$("$case_dir/bin/convert.sh" "$in/c.jpg" 85)" "JPEG 向き $n"
		! is_lossless_webp "$in/c.webp" || bad "JPEG 向き $n: 可逆を試している"
		rm -f "$in/c.webp"
	done
}

# 可逆の書き出しに失敗しても、画質 N の出力で成功すること
case_png_lossless_failure_is_ignored() {
	local kind action want in="$case_dir/in"
	mkdir -p "$in" "$case_dir/bin"
	make_dots "$in/a.png"
	cwebp -quiet -q 85 -metadata icc "$in/a.png" -o "$case_dir/want.webp"
	want=$(md5 -q "$case_dir/want.webp")
	for kind in nonzero garbage empty; do
		# $a はスタブの中で展開される。ここで展開させない。
		# shellcheck disable=SC2016
		case "$kind" in
		nonzero) action='echo x >"$a"; exit 1' ;;
		garbage) action='echo x >"$a"; exit 0' ;;
		empty) action=': >"$a"; exit 0' ;;
		esac
		cat >"$case_dir/bin/cwebp" <<STUB
#!/bin/bash
case " \$* " in
*" -lossless "*)
	echo called >>"$case_dir/called.txt"
	for a in "\$@"; do :; done
	$action
	;;
esac
exec "$(command -v cwebp)" "\$@"
STUB
		chmod +x "$case_dir/bin/cwebp"
		rm -f "$case_dir/called.txt"
		assert_eq "$in/a.webp" "$(PATH="$case_dir/bin:$PATH" "$conv" "$in/a.png" 85)" "$kind"
		[ -s "$case_dir/called.txt" ] || bad "(前提) $kind: 可逆を試していない"
		assert_eq "$want" "$(md5 -q "$in/a.webp")" "$kind: 画質 85 の出力と同じ"
		rm -f "$in/a.webp"
	done
}

case_jpeg_to_webp() {
	setup base.jpg
	out=$("$conv" "$case_dir/base.jpg" 85)
	assert_eq "$case_dir/base.webp" "$out" "出力パス"
	assert_image "$case_dir/base.webp" webp
	assert_dir_exactly "$case_dir" base.jpg base.webp
}

# 拡張子の大文字小文字を区別しないこと
case_uppercase_jpg_to_webp() {
	setup base.jpg
	mv "$case_dir/base.jpg" "$case_dir/BASE.JPG"
	out=$("$conv" "$case_dir/BASE.JPG" 85)
	assert_eq "$case_dir/BASE.webp" "$out" "出力パス"
	assert_image "$case_dir/BASE.webp" webp
}

case_tiff_to_webp() {
	setup base.tiff
	out=$("$conv" "$case_dir/base.tiff" 85)
	assert_eq "$case_dir/base.webp" "$out" "出力パス"
	assert_image "$case_dir/base.webp" webp
	# 中間変換の一時ファイルが漏れていないことも見る
	assert_dir_exactly "$case_dir" base.tiff base.webp
}

# GIF は gif2webp が担当する (cwebp では読めない)
case_gif_to_webp() {
	setup base.gif
	out=$("$conv" "$case_dir/base.gif" 85)
	assert_eq "$case_dir/base.webp" "$out" "出力パス"
	assert_image "$case_dir/base.webp" webp
	assert_dir_exactly "$case_dir" base.gif base.webp
}

# 相対パスや、ドットを含むディレクトリ・拡張子の無い名前でも出力先が狂わないこと
case_relative_and_dotted_paths() {
	mkdir -p "$case_dir/v1.0"
	cp "$assets/base.png" "$case_dir/rel.png"
	cp "$assets/base.png" "$case_dir/v1.0/noext"
	assert_eq "./rel.webp" "$(cd "$case_dir" && "$conv" rel.png 85)" "相対パスの出力"
	assert_eq "$case_dir/v1.0/noext.webp" "$("$conv" "$case_dir/v1.0/noext" 85)" "拡張子なしの出力"
	assert_dir_exactly "$case_dir/v1.0" noext noext.webp
	assert_image "$case_dir/rel.webp" webp
	assert_eq "$case_dir/rel-1.webp" "$("$conv" "$case_dir//rel.png" 85 WEBP)" \
		"連続した / と大文字の出力形式"
}

# HEIC は sips で PNG に中間変換してから cwebp に渡す経路
case_heic_to_webp() {
	setup base.heic
	out=$("$conv" "$case_dir/base.heic" 85)
	assert_eq "$case_dir/base.webp" "$out" "出力パス"
	assert_image "$case_dir/base.webp" webp
	assert_dir_exactly "$case_dir" base.heic base.webp
}

case_output_avif() {
	setup base.png
	out=$("$conv" "$case_dir/base.png" 85 avif 2>/dev/null)
	if [ -z "$avif_out" ]; then
		# 書き出せない macOS では失敗にして、元ファイルだけを残すこと
		assert_eq "$reason_other" "$out" "書き出せないときの理由"
		assert_dir_exactly "$case_dir" base.png
		return
	fi
	assert_eq "$case_dir/base.avif" "$out" "出力パス"
	assert_image "$case_dir/base.avif" avif
	assert_dir_exactly "$case_dir" base.png base.avif
}

case_output_jpeg() {
	setup base.png
	out=$("$conv" "$case_dir/base.png" 85 jpeg)
	assert_eq "$case_dir/base.jpg" "$out" "出力パス"
	assert_image "$case_dir/base.jpg" jpeg
	assert_dir_exactly "$case_dir" base.png base.jpg
}

case_output_png() {
	setup base.jpg
	out=$("$conv" "$case_dir/base.jpg" 85 png)
	assert_eq "$case_dir/base.png" "$out" "出力パス"
	assert_image "$case_dir/base.png" png
	assert_dir_exactly "$case_dir" base.jpg base.png
}

# ICC プロファイルを落とさないこと。直行経路 (PNG) と sips 中間変換の経路
# (TIFF) の両方で見る。中間変換の側で -metadata icc を付け忘れると、
# Display P3 の写真 (iPhone の HEIC など) が sRGB 扱いの WebP になる。
case_icc_profile_is_kept() {
	if [ ! -s "$assets/p3.png" ] || [ ! -s "$assets/p3.tiff" ]; then
		# Display P3 のプロファイルが無い環境では確かめられない
		return 0
	fi
	setup p3.png p3.tiff
	local got
	for name in p3.png p3.tiff; do
		"$conv" "$case_dir/$name" 85 >/dev/null
		got=$(sips -g profile "$case_dir/${name%.*}.webp" 2>/dev/null | awk -F': ' '/profile:/ {print $2}')
		assert_eq "Display P3" "$got" "[$name] の出力が ICC を保っている"
		rm -f "$case_dir/${name%.*}.webp"
	done
}

# lossless / 100 / 0。AVIF の 100 と lossless は 99 に丸める経路を通る
# (sips は formatOptions 100 / best を Error 13 で拒む)。
case_quality_extremes() {
	# 品質ごとにサブディレクトリを作って撒くので、case_dir 直下には何も置かない
	local q fmt out
	# webp と avif は拡張子が形式名と同じなので、そのまま使える。
	for fmt in webp $avif_out; do
		for q in lossless 100 0; do
			mkdir -p "$case_dir/$fmt-$q"
			cp "$assets/base.png" "$case_dir/$fmt-$q/base.png"
			out=$("$conv" "$case_dir/$fmt-$q/base.png" "$q" "$fmt")
			assert_eq "$case_dir/$fmt-$q/base.$fmt" "$out" "$fmt 品質 $q の出力パス"
			assert_image "$case_dir/$fmt-$q/base.$fmt" "$fmt"
		done
	done
}

# 呼び出し側の検証をすり抜けた不正な品質でも、既定値 (85) で変換できること。
# 中身まで既定値の出力と比べる。桁あふれした数や先頭ゼロの数が素通りしても、
# 形式によっては変換自体は成功してしまうため。
case_quality_invalid() {
	local q out want
	setup base.png
	"$conv" "$case_dir/base.png" 85 >/dev/null
	want=$(md5 -q "$case_dir/base.webp")
	for q in abc 101 150 "" -1 +5 85.5 " 85" LOSSLESS 007 0100 ８５ 99999999999999999999; do
		mkdir -p "$case_dir/q"
		cp "$assets/base.png" "$case_dir/q/base.png"
		out=$("$conv" "$case_dir/q/base.png" "$q" 2>"$case_dir/err.txt")
		assert_eq "$case_dir/q/base.webp" "$out" "品質 [$q] の出力パス"
		assert_eq "$want" "$(md5 -q "$case_dir/q/base.webp")" "品質 [$q] は 85 と同じ出力"
		assert_eq "" "$(cat "$case_dir/err.txt")" "品質 [$q] の stderr"
		rm -rf "$case_dir/q"
	done
	# AVIF は 100 を 99 に丸めている。先頭ゼロがその丸めをすり抜けないこと。
	[ -z "$avif_out" ] ||
		assert_eq "$case_dir/base.avif" "$("$conv" "$case_dir/base.png" 0100 avif 2>/dev/null)" "avif の 0100"
	# 正しい値まで 85 に落としていないこと
	for q in 0 9 10 99 100 lossless; do
		rm -f "$case_dir/base.webp"
		assert_eq "$case_dir/base.webp" "$("$conv" "$case_dir/base.png" "$q")" "品質 [$q] の出力パス"
		[ "$(md5 -q "$case_dir/base.webp")" != "$want" ] || bad "品質 [$q] が 85 として扱われた"
	done
}

# 入力が出力形式と同じなら変換しない (トリムが無効なので必ず SKIP)
case_skip_same_format() {
	setup base.webp base.jpg base.png
	cp "$case_dir/base.jpg" "$case_dir/base.jpeg"
	cp "$case_dir/base.jpg" "$case_dir/base.jpe"
	assert_eq "SKIP" "$("$conv" "$case_dir/base.webp" 85 webp)" "webp 入力 → webp"
	assert_eq "SKIP" "$("$conv" "$case_dir/base.jpg" 85 jpeg)" "jpg 入力 → jpeg"
	assert_eq "SKIP" "$("$conv" "$case_dir/base.jpeg" 85 jpeg)" "jpeg 入力 → jpeg"
	assert_eq "SKIP" "$("$conv" "$case_dir/base.jpe" 85 jpeg)" "jpe 入力 → jpeg"
	assert_eq "SKIP" "$("$conv" "$case_dir/base.png" 85 png)" "png 入力 → png"
	# SKIP なので新しいファイルは 1 つも作られない
	assert_dir_exactly "$case_dir" base.webp base.jpg base.jpeg base.jpe base.png
}

# アニメーション WebP を同じ形式へ書き戻さないこと。
# この経路は sips で PNG に中間変換するため 1 フレームに潰れる。潰れた出力を
# 「変換成功」と扱うと、アニメーションが失われたまま元ファイルがゴミ箱へ行く。
#
# この判定に届くのは「同じ形式 + 削れる余白あり」のときだけで、余白の測定には
# Trim が要る。ソースツリーには Trim が無いので、矩形を返すだけのスタブを置いた
# コピーを作って呼ぶ (convert.sh は自分と同じディレクトリの Trim を見る)。
# スタブを置かないと手前の「同じ形式は SKIP」で止まり、判定を壊しても
# 気づけないテストになる。
case_animated_webp_is_skipped() {
	setup anim.webp base.webp
	local sandbox out
	sandbox="$case_dir/bin"
	make_trim_sandbox "$sandbox"

	# まずスタブが効いていることを確かめる。静止画の webp は「余白あり」と
	# 見なされて再エンコードされるはず。ここが SKIP なら、下の判定は
	# アニメーションとは無関係に通ってしまう。
	out=$("$sandbox/convert.sh" "$case_dir/base.webp" 85 webp 1)
	assert_eq "$case_dir/base-1.webp" "$out" "(前提) 静止画 webp は余白があれば再エンコードされる"

	# 本題。同じ条件でもアニメーションなら SKIP でなければならない。
	assert_eq "SKIP" "$("$sandbox/convert.sh" "$case_dir/anim.webp" 85 webp 1)" \
		"アニメーション webp はトリム有効でも SKIP"
	# トリムが無効なら、そもそも同じ形式なので SKIP
	assert_eq "SKIP" "$("$conv" "$case_dir/anim.webp" 85 webp)" "アニメーション webp → webp"
	assert_dir_exactly "$case_dir" anim.webp base.webp base-1.webp bin
}

# 向きの印が付いた画像は、画素を回してから WebP / AVIF にすること。印を読む Trim は
# スタブにして、向きごとの操作の対応と経路だけを見る (印の読み取りは bundle.sh)。
make_orientation_sandbox() {
	# <ディレクトリ> <向き> [余白の矩形]
	make_trim_sandbox "$1"
	cat >"$1/Trim" <<STUB
#!/bin/sh
case "\$1" in
--inspect) echo "$2 OK" ;;
--transparent) echo "OPAQUE" ;;
*) echo "${3:-NONE}" ;;
esac
STUB
}

case_orientation_is_applied() {
	local row n f fmt out size
	mkdir -p "$case_dir/in"
	make_quad "$case_dir/in/a.png"
	sips -s format tiff "$case_dir/in/a.png" --out "$case_dir/in/b.tiff" >/dev/null 2>&1
	pad_file "$case_dir/in/a.png"
	# 8 通りの対応は 1 つの経路で見れば足りる。残りの経路は向き 6 だけで見る
	# (形式との全組み合わせは bundle.sh が見ている)。
	for row in "1 a.png webp" "2 a.png webp" "3 a.png webp" "4 a.png webp" \
		"5 a.png webp" "7 a.png webp" "8 a.png webp" "6 a.png webp" \
		"6 a.png avif" "6 b.tiff webp" "6 b.tiff avif"; do
		# shellcheck disable=SC2086
		set -- $row
		n=$1 f=$2 fmt=$3
		[ "$fmt" = "avif" ] && [ -z "$avif_out" ] && continue
		make_orientation_sandbox "$case_dir/bin" "$n"
		# 5〜8 は縦横が入れ替わる
		if [ "$n" -ge 5 ]; then size="160 240"; else size="240 160"; fi
		out=$("$case_dir/bin/convert.sh" "$case_dir/in/$f" 85 "$fmt" 2>/dev/null)
		assert_eq "$(expected_corners "$n")" "$(corners "$out")" "向き $n ${f}→$fmt"
		assert_eq "$size" "$(sips -g pixelWidth -g pixelHeight "$out" 2>/dev/null |
			awk '/pixel/ {printf "%s%s", s, $2; s = " "}')" "向き $n ${f}→$fmt の寸法"
		rm -f "$out"
	done
	# JPEG は sips が印を引き継ぐ。画素まで回すと二重に回る
	out=$("$case_dir/bin/convert.sh" "$case_dir/in/a.png" 85 jpeg)
	assert_eq "RGBY" "$(corners "$out")" "jpeg への変換では回さない"
	rm -f "$out"
	assert_dir_exactly "$case_dir/in" a.png b.tiff
}

# 余白の矩形は回す前の座標。切り出してから回すこと。
# 左上の赤だけを横長に切り出すと、向き 6 では縦長の赤になる。
case_orientation_with_trim() {
	local f fmt out
	mkdir -p "$case_dir/in"
	make_quad "$case_dir/in/a.png"
	sips -s format tiff "$case_dir/in/a.png" --out "$case_dir/in/b.tiff" >/dev/null 2>&1
	cwebp -quiet -lossless "$case_dir/in/a.png" -o "$case_dir/in/c.webp"
	make_orientation_sandbox "$case_dir/bin" 6 "5 5 90 50 240 160"
	for f in a.png b.tiff c.webp; do
		for fmt in webp $avif_out; do
			out=$("$case_dir/bin/convert.sh" "$case_dir/in/$f" 85 "$fmt" 1 2>/dev/null)
			assert_eq "RRRR" "$(corners "$out")" "${f}→$fmt"
			assert_eq "50 90" "$(sips -g pixelWidth -g pixelHeight "$out" 2>/dev/null |
				awk '/pixel/ {printf "%s%s", s, $2; s = " "}')" "${f}→$fmt の寸法"
			rm -f "$out"
		done
	done
	# 削れる余白が無ければ、向きの印が付いていても同じ形式は対象外のまま
	make_orientation_sandbox "$case_dir/bin" 6
	assert_eq "SKIP" "$("$case_dir/bin/convert.sh" "$case_dir/in/c.webp" 85 webp 1)" "余白なしの webp→webp"
}

# 途中で切れた画像を sips -r に直接渡すと、欠けた部分を灰色で埋めて成功を返す。
# それを成功と数えると、元ファイルがゴミ箱へ行く。
#
# 切れた画像は先に Trim の検査が弾くが、検査は構造しか見ない。スタブに「切れて
# いない」と答えさせ、検査を通り抜けた破損を後段が弾くことを見る。
case_orientation_truncated_input() {
	local f n
	mkdir -p "$case_dir/in"
	make_orientation_sandbox "$case_dir/bin" 6
	for f in base.png base.jpg base.heic base.tiff; do
		n=$(stat -f %z "$assets/raw/$f")
		head -c $((n / 2)) "$assets/raw/$f" >"$case_dir/in/$f"
		assert_prefix "FAIL:" "$("$case_dir/bin/convert.sh" "$case_dir/in/$f" 85 2>/dev/null)" "途中で切れた $f"
		assert_dir_exactly "$case_dir/in" "$f"
		rm -f "$case_dir/in/$f"
	done
}

# 回せなかったら失敗にすること (倒れたままの画像を成功にしない)。
# 一時ディレクトリも残さない。
case_orientation_failure() {
	local kind action fmt
	setup base.png
	mkdir -p "$case_dir/tmp" "$case_dir/stub"
	make_orientation_sandbox "$case_dir/bin" 6
	for kind in nonzero noout; do
		if [ "$kind" = "nonzero" ]; then action="exit 1"; else action="exit 0"; fi
		cat >"$case_dir/stub/sips" <<STUB
#!/bin/bash
for a in "\$@"; do [ "\$a" = "-r" ] && $action; done
exec /usr/bin/sips "\$@"
STUB
		chmod +x "$case_dir/stub/sips"
		for fmt in webp avif; do
			assert_eq "$reason_other" "$(TMPDIR="$case_dir/tmp" PATH="$case_dir/stub:$PATH" \
				"$case_dir/bin/convert.sh" "$case_dir/base.png" 85 "$fmt" 2>/dev/null)" "[$kind $fmt]"
			assert_eq "0" "$(count_files "$case_dir/tmp")" "[$kind $fmt] 一時ディレクトリの残り"
		done
	done
	assert_dir_exactly "$case_dir" base.png bin stub tmp
}

# 向きの印が無い画像は、Trim が無いときと同じ出力になること
case_orientation_none() {
	local want
	setup base.png
	"$conv" "$case_dir/base.png" 85 >/dev/null
	want=$(md5 -q "$case_dir/base.webp")
	rm -f "$case_dir/base.webp"
	make_orientation_sandbox "$case_dir/bin" 1
	assert_eq "$case_dir/base.webp" "$("$case_dir/bin/convert.sh" "$case_dir/base.png" 85)" "出力パス"
	assert_eq "$want" "$(md5 -q "$case_dir/base.webp")" "出力"
}

# 途中で切れていると分かった画像と、検査の答えが想定外だった画像は変換しない。
# 判定そのものは bundle.sh が実物の Trim で見る。素材は切れていないので、答えを
# 無視すると変換に成功してしまい、ここで分かる。
make_inspect_sandbox() {
	# <ディレクトリ> <--inspect の答え> [終了コード]
	make_trim_sandbox "$1"
	cat >"$1/Trim" <<STUB
#!/bin/sh
case "\$1" in
--inspect) echo "$2"; exit ${3:-0} ;;
--transparent) echo "OPAQUE" ;;
*) echo "10 10 200 100 240 135" ;;
esac
STUB
}

case_input_truncated() {
	local answer fmt bin="$case_dir/bin"
	mkdir -p "$case_dir/in"
	cp "$assets/base.tiff" "$assets/base.png" "$case_dir/in/"
	for answer in "1 TRUNCATED" "6 TRUNCATED"; do
		make_inspect_sandbox "$bin" "$answer"
		for fmt in webp avif jpeg png; do
			assert_eq "FAIL:画像が途中で切れている" \
				"$("$bin/convert.sh" "$case_dir/in/base.tiff" 85 "$fmt")" "[$answer] $fmt"
		done
		# 同じ形式は、切り出しで再エンコードするときだけ失敗になる
		assert_eq "FAIL:画像が途中で切れている" \
			"$("$bin/convert.sh" "$case_dir/in/base.png" 85 png 1)" "[$answer] 余白ありの png→png"
		assert_eq "SKIP" "$("$bin/convert.sh" "$case_dir/in/base.png" 85 png)" "[$answer] png→png"
	done
	assert_dir_exactly "$case_dir/in" base.png base.tiff
}

# 画像を複数含むファイルが 1 枚になる変換では、KEEP: を付けて返すこと。付け忘れると、
# 残りの画像ごと元ファイルがゴミ箱へ行く。判定そのものは bundle.sh が見る。
case_multiple_images_are_kept() {
	local fmt ext out bin="$case_dir/bin" in="$case_dir/in"
	mkdir -p "$in"
	cp "$assets/base.tiff" "$assets/base.gif" "$assets/base.png" "$in/"
	make_inspect_sandbox "$bin" "1 MULTIPLE"
	for fmt in webp $avif_out jpeg png; do
		ext=$fmt
		[ "$fmt" = "jpeg" ] && ext=jpg
		out=$("$bin/convert.sh" "$in/base.tiff" 85 "$fmt")
		if [ "$fmt" = "png" ]; then
			assert_eq "KEEP:$in/base-1.png" "$out" "tiff→png"
		else
			assert_eq "KEEP:$in/base.$ext" "$out" "tiff→$fmt"
		fi
		assert_image "${out#KEEP:}" "$fmt"
		rm -f "${out#KEEP:}"
	done
	# gif2webp は動きを保つので、今までどおり元ファイルを片付けてよい
	assert_eq "$in/base.webp" "$("$bin/convert.sh" "$in/base.gif" 85 webp)" "gif→webp"
	rm -f "$in/base.webp"
	assert_eq "KEEP:$in/base.jpg" "$("$bin/convert.sh" "$in/base.gif" 85 jpeg)" "gif→jpeg"
	rm -f "$in/base.jpg"
	# 余白を削るためだけに 1 枚へ減らさない
	assert_eq "SKIP" "$("$bin/convert.sh" "$in/base.png" 85 png 1)" "余白ありの png→png"

	# 失敗は失敗のまま
	make_encoder_stub "$case_dir/stub" cwebp nonzero
	assert_eq "$reason_other" \
		"$(PATH="$case_dir/stub:$PATH" "$bin/convert.sh" "$in/base.tiff" 85 webp 2>/dev/null)" "エンコーダの失敗"
	assert_dir_exactly "$in" base.gif base.png base.tiff

	# 向きの補正も効くこと
	make_quad "$in/quad.png"
	sips -s format tiff "$in/quad.png" --out "$in/quad.tiff" >/dev/null 2>&1
	make_inspect_sandbox "$bin" "6 MULTIPLE"
	out=$("$bin/convert.sh" "$in/quad.tiff" 85 webp)
	assert_eq "KEEP:$in/quad.webp" "$out" "向き 6 の tiff→webp"
	assert_eq "$(expected_corners 6)" "$(corners "${out#KEEP:}")" "向き 6 の四隅"
}

case_input_inspection_unexpected() {
	local answer bin="$case_dir/bin"
	setup base.png
	for answer in "" "1" "0 OK" "9 OK" "66 OK" "1 OK x" "0 MULTIPLE" "1 MULTIPLE x" "FAIL:x" "10 10 200 100 240 135"; do
		make_inspect_sandbox "$bin" "$answer"
		assert_eq "FAIL:元の画像を確かめられない" \
			"$("$bin/convert.sh" "$case_dir/base.png" 85 jpeg)" "[$answer]"
	done
	make_inspect_sandbox "$bin" "1 OK" 1
	assert_eq "FAIL:元の画像を確かめられない" \
		"$("$bin/convert.sh" "$case_dir/base.png" 85 jpeg)" "異常終了"
	assert_dir_exactly "$case_dir" base.png bin
}

case_unknown_format() {
	setup base.png
	assert_eq "FAIL:未知の出力形式" "$("$conv" "$case_dir/base.png" 85 tiff)" "未知の出力形式"
	assert_dir_exactly "$case_dir" base.png
}

case_bad_arguments() {
	assert_eq "FAIL:引数なし" "$("$conv")" "引数なし"
	assert_eq "FAIL:ファイルが存在しない" "$("$conv" "$case_dir/no-such-file.png" 85)" "存在しないパス"
}

# フォルダをドロップしても消さない・触らないこと
case_folder_is_rejected() {
	mkdir -p "$case_dir/album"
	cp "$assets/base.png" "$case_dir/album/inside.png"
	assert_prefix "FAIL:" "$("$conv" "$case_dir/album" 85)" "フォルダ"
	assert_dir_exactly "$case_dir" album
	assert_dir_exactly "$case_dir/album" inside.png
}

# 壊れたファイルは FAIL を返し、予約した出力名の残骸を残さないこと。
# ここが崩れると、変換できていないのに元ファイルが削除される事故になる。
case_broken_file_leaves_nothing() {
	mkdir -p "$case_dir"
	echo bad >"$case_dir/broken.png"
	assert_prefix "FAIL:" "$("$conv" "$case_dir/broken.png" 85 2>/dev/null)" "壊れた PNG"
	assert_dir_exactly "$case_dir" broken.png
}

# 失敗の理由は決まった日本語だけで、ツールの出力 (英語・フルパス) を混ぜないこと。
# 利用者にはこの文言がそのままダイアログに出る。
reason_unreadable="FAIL:画像として読み込めない（壊れているか、対応していない形式）"
reason_other="FAIL:変換できない（画像の破損、拡張子と中身の不一致、空き容量の不足などが考えられる）"

case_reason_unreadable() {
	local row input fmt
	mkdir -p "$case_dir/in"
	for row in "a.png webp" "a.jpg webp" "a.gif webp" "a.heic webp" \
		"a.png avif" "a.png jpeg" "a.jpg png"; do
		input=${row% *} fmt=${row#* }
		echo bad >"$case_dir/in/$input"
		assert_eq "$reason_unreadable" \
			"$("$conv" "$case_dir/in/$input" 85 "$fmt" 2>"$case_dir/err.txt")" "${input}→$fmt"
		assert_dir_exactly "$case_dir/in" "$input"
		# 原因を調べられるよう、ツールの出力は stderr に残す
		[ -s "$case_dir/err.txt" ] || bad "${input}→$fmt: stderr が空"
		rm -f "$case_dir/in/$input"
	done
	cp "$assets/base.png" "$case_dir/in/secret.png"
	chmod 000 "$case_dir/in/secret.png"
	assert_eq "FAIL:読み取り権限なし" "$("$conv" "$case_dir/in/secret.png" 85 2>/dev/null)" "読み取り権限なし"
	: >"$case_dir/in/empty.png"
	assert_eq "$reason_unreadable" "$("$conv" "$case_dir/in/empty.png" 85 2>/dev/null)" "0 バイト"
}

# WebP は縦横 16383px まで。画像は壊れていないので、そうと分かる理由を返す。
case_reason_too_large() {
	local reason="FAIL:WebP にできる大きさ（縦横 16383px まで）を超えている" ext
	mkdir -p "$case_dir"
	sips -z 17000 8 "$assets/base.png" --out "$case_dir/tall.png" >/dev/null 2>&1
	sips -s format tiff "$case_dir/tall.png" --out "$case_dir/tall.tiff" >/dev/null 2>&1
	assert_eq "17000" "$(sips -g pixelHeight "$case_dir/tall.tiff" 2>/dev/null |
		awk '/pixelHeight/ {print $2}')" "(前提) 素材の高さ"
	sips -s format gif "$case_dir/tall.png" --out "$case_dir/tall.gif" >/dev/null 2>&1
	for ext in png tiff gif; do
		assert_eq "$reason" "$("$conv" "$case_dir/tall.$ext" 85 2>/dev/null)" "$ext"
	done
	assert_dir_exactly "$case_dir" tall.png tall.tiff tall.gif
}

# 入力は読めるのに変換できなかった場合
case_reason_encoder_failure() {
	local kind
	setup base.png
	cp "$assets/base.png" "$case_dir/BAD_DIMENSION.png"
	for kind in nonzero garbage; do
		make_encoder_stub "$case_dir/$kind" cwebp "$kind"
		assert_eq "$reason_other" \
			"$(PATH="$case_dir/$kind:$PATH" "$conv" "$case_dir/base.png" 85 2>/dev/null)" "$kind"
	done
	# エラーに含まれるパスを、大きさの超過と取り違えないこと
	mkdir -p "$case_dir/echo"
	# shellcheck disable=SC2016
	printf '#!/bin/bash\necho "Error: $*" >&2\nexit 1\n' >"$case_dir/echo/cwebp"
	chmod +x "$case_dir/echo/cwebp"
	assert_eq "$reason_other" \
		"$(PATH="$case_dir/echo:$PATH" "$conv" "$case_dir/BAD_DIMENSION.png" 85 2>/dev/null)" \
		"名前に BAD_DIMENSION を含む"
	# 変換ツールが無いだけなのに、画像のせいにしないこと
	assert_eq "FAIL:cwebp が無い (brew install webp)" \
		"$(PATH=/usr/bin:/bin:/usr/sbin:/sbin "$conv" "$case_dir/base.png" 85 2>/dev/null)" "cwebp が無い"
	assert_dir_exactly "$case_dir" base.png BAD_DIMENSION.png nonzero garbage echo
}

# 拡張子しか無い名前 (.png) でも、元の名前が残ること
case_dotfile_name() {
	mkdir -p "$case_dir"
	cp "$assets/base.png" "$case_dir/.png"
	cp "$assets/base.png" "$case_dir/.photo.png"
	assert_eq "$case_dir/.png.webp" "$("$conv" "$case_dir/.png" 85)" ".png"
	assert_eq "$case_dir/.png-1.webp" "$("$conv" "$case_dir/.png" 85)" ".png の 2 回目"
	assert_eq "$case_dir/.photo.webp" "$("$conv" "$case_dir/.photo.png" 85)" ".photo.png"
	assert_dir_exactly "$case_dir" .png .photo.png .png.webp .png-1.webp .photo.webp
}

case_tricky_file_names() {
	setup base.png
	local name out
	for name in "with space.png" "日本語.png" "絵文字🎨.png"; do
		cp "$case_dir/base.png" "$case_dir/$name"
		out=$("$conv" "$case_dir/$name" 85)
		assert_eq "$case_dir/${name%.png}.webp" "$out" "[$name] の出力パス"
		assert_image "$case_dir/${name%.png}.webp" webp
	done
	# 採番も残骸の後始末も、この手の名前で壊れやすい
	assert_dir_exactly "$case_dir" base.png \
		"with space.png" "with space.webp" \
		"日本語.png" "日本語.webp" \
		"絵文字🎨.png" "絵文字🎨.webp"
}

# 異常終了したコマンドの出力 (nonzero) も、正常終了したのに壊れている出力
# (garbage) も成功にしないこと。成功にすると元ファイルがゴミ箱へ行く。
case_broken_output_is_not_success() {
	local row cmd input fmt ext kind d out before
	# <失敗させるコマンド> <入力> <出力形式> <出力の拡張子>
	# base.heic は sips の中間変換、base.png → avif / jpeg は sips の直接書き出し
	for row in "cwebp base.png webp webp" "cwebp base.heic webp webp" \
		"gif2webp base.gif webp webp" "sips base.heic webp webp" \
		"sips base.png avif avif" "sips base.png jpeg jpg" "sips base.jpg png png"; do
		# shellcheck disable=SC2086
		set -- $row
		cmd=$1 input=$2 fmt=$3 ext=$4
		for kind in nonzero garbage; do
			d="$case_dir/$cmd-$input-$fmt-$kind"
			mkdir -p "$d/in"
			cp "$assets/$input" "$d/in/$input"
			# 既にある同名のファイル。失敗の片付けで巻き込んではいけない。
			echo "existing" >"$d/in/base.$ext"
			before=$(md5 -q "$d/in/$input")
			make_encoder_stub "$d/bin" "$cmd" "$kind"
			out=$(PATH="$d/bin:$PATH" "$conv" "$d/in/$input" 85 "$fmt" 2>/dev/null)
			assert_prefix "FAIL:" "$out" "[$cmd ${input}→$fmt $kind]"
			assert_eq "$before" "$(md5 -q "$d/in/$input")" "[$cmd ${input}→$fmt $kind] 元ファイル"
			assert_eq "existing" "$(cat "$d/in/base.$ext")" "[$cmd ${input}→$fmt $kind] 既存の同名ファイル"
			assert_dir_exactly "$d/in" "$input" "base.$ext"
		done
	done
}

# 出力先への cp が途中で失敗した場合 (容量不足など)。途中で切れた JPEG は sips -g
# では正常に見えるので、cp の失敗を見て弾くしかない。
case_truncated_by_failed_copy() {
	local row
	setup base.png base.gif base.heic
	mkdir -p "$case_dir/bin"
	cat >"$case_dir/bin/cp" <<'STUB'
#!/bin/bash
dest="${!#}"
head -c "$(($(wc -c <"$1") / 2))" "$1" >"$dest"
exit 1
STUB
	chmod +x "$case_dir/bin/cp"
	for row in "base.png jpeg" "base.png webp" "base.gif webp" "base.heic webp"; do
		assert_eq "FAIL:出力を書き込めない" "$(PATH="$case_dir/bin:$PATH" \
			"$conv" "$case_dir/${row% *}" 85 "${row#* }" 2>/dev/null)" "$row"
	done
	assert_dir_exactly "$case_dir" base.png base.gif base.heic bin
}

# エンコーダに、出力先のフォルダへ直接書かせないこと。途中で強制終了されると、
# 壊れた出力が利用者のフォルダに残る。
case_encoders_write_to_tmpdir() {
	local row cmd
	setup base.png base.gif base.heic
	mkdir -p "$case_dir/bin"
	for cmd in cwebp gif2webp sips; do
		cat >"$case_dir/bin/$cmd" <<STUB
#!/bin/bash
prev=""
for a in "\$@"; do
	case "\$prev" in -o | --out) echo "\$a" >>"$case_dir/written.txt" ;; esac
	prev=\$a
done
exec "$(command -v "$cmd")" "\$@"
STUB
		chmod +x "$case_dir/bin/$cmd"
	done
	for row in "base.png webp" "base.gif webp" "base.heic webp" "base.png jpeg"; do
		: >"$case_dir/written.txt"
		assert_prefix "$case_dir/base" \
			"$(PATH="$case_dir/bin:$PATH" "$conv" "$case_dir/${row% *}" 85 "${row#* }")" "$row"
		[ -s "$case_dir/written.txt" ] || bad "(前提) $row: 書き出し先を記録できていない"
		if grep -qF "$case_dir/base" "$case_dir/written.txt"; then
			bad "$row: 出力先へ直接書いている"
		fi
	done
}

# 2 コマの小さな GIF (1x1)。WebP にすると必ず大きくなる。
make_tiny_gif() {
	# <出力パス>
	{
		printf 'GIF89a\1\0\1\0\200\0\0\0\0\0\377\377\377'
		printf '\41\371\4\0\12\0\0\0\54\0\0\0\0\1\0\1\0\0\2\2\104\1\0'
		printf '\41\371\4\0\12\0\0\0\54\0\0\0\0\1\0\1\0\0\2\2\114\1\0'
		printf '\73'
	} >"$1"
}

# 第 5 引数が 1 なら、WebP / AVIF が元より大きくなったときに出力を捨て、元ファイルにも
# 既存の同名のファイルにも触らないこと。
case_larger_output_is_discarded() {
	local in="$case_dir/in" before size n
	mkdir -p "$in" "$case_dir/tmp"
	make_tiny_gif "$in/a.gif"
	echo existing >"$in/a.webp"
	before=$(md5 -q "$in/a.gif")
	assert_eq "LARGER" "$(TMPDIR="$case_dir/tmp" "$conv" "$in/a.gif" 85 webp 0 1)" "gif→webp"
	assert_eq "$before existing" "$(md5 -q "$in/a.gif") $(cat "$in/a.webp")" "元と既存のファイル"
	assert_dir_exactly "$in" a.gif a.webp
	assert_eq "0" "$(count_files "$case_dir/tmp")" "一時ディレクトリの残り"

	# ちょうど同じ大きさなら捨てない。1 バイトでも大きければ捨てる
	rm -f "$in/a.webp"
	cp "$in/a.gif" "$in/b.gif"
	pad_file "$in/b.gif"
	assert_eq "$in/b.webp" "$("$conv" "$in/b.gif" 85 webp 0 1)" "(前提) 詰め物をすれば変換される"
	size=$(stat -f %z "$in/b.webp")
	n=$(stat -f %z "$in/a.gif")
	rm -f "$in/b.gif" "$in/b.webp"
	head -c $((size - n - 1)) /dev/zero >>"$in/a.gif"
	assert_eq "LARGER" "$("$conv" "$in/a.gif" 85 webp 0 1)" "1 バイト大きい"
	printf '\0' >>"$in/a.gif"
	assert_eq "$in/a.webp" "$("$conv" "$in/a.gif" 85 webp 0 1)" "同じ大きさ"

	cwebp -quiet -q 0 "$assets/raw/base.png" -o "$in/c.webp"
	[ -z "$avif_out" ] || assert_eq "LARGER" "$("$conv" "$in/c.webp" 100 avif 0 1)" "webp→avif"

	# 1 枚になる画像でも、大きくなるなら出力を残さない
	make_inspect_sandbox "$case_dir/bin" "1 MULTIPLE"
	sips -s format jpeg -s formatOptions 0 "$assets/raw/base.png" --out "$in/d.jpg" >/dev/null 2>&1
	assert_eq "LARGER" "$("$case_dir/bin/convert.sh" "$in/d.jpg" lossless webp 0 1)" "複数の画像"
	assert_dir_exactly "$in" a.gif a.webp c.webp d.jpg
}

# 既定では、大きくなっても変換すること。有効になるのは 1 だけ
case_larger_output_is_converted_by_default() {
	local in="$case_dir/in" before arg
	mkdir -p "$in"
	make_tiny_gif "$in/a.gif"
	echo existing >"$in/a.webp"
	before=$(md5 -q "$in/a.gif")
	assert_eq "$in/a-1.webp" "$("$conv" "$in/a.gif" 85)" "省略時"
	[ "$(stat -f %z "$in/a-1.webp")" -gt "$(stat -f %z "$in/a.gif")" ] || bad "(前提) 元より大きい"
	assert_eq "$before existing" "$(md5 -q "$in/a.gif") $(cat "$in/a.webp")" "元と既存のファイル"
	for arg in "" 0 on 2; do
		rm -f "$in/a-1.webp"
		assert_eq "$in/a-1.webp" "$("$conv" "$in/a.gif" 85 webp 0 "$arg")" "第 5 引数 [$arg]"
	done

	# 1 枚になる画像は、大きくなっても元を残す印が付く
	make_inspect_sandbox "$case_dir/bin" "1 MULTIPLE"
	sips -s format jpeg -s formatOptions 0 "$assets/raw/base.png" --out "$in/d.jpg" >/dev/null 2>&1
	assert_eq "KEEP:$in/d.webp" "$("$case_dir/bin/convert.sh" "$in/d.jpg" lossless)" "複数の画像"
}

# 縮小だけが目的とは言えない変換は、第 5 引数が 1 でも、大きくなった出力を捨てないこと
case_larger_output_is_kept() {
	local in="$case_dir/in" n
	mkdir -p "$in"
	make_tiny_gif "$in/a.gif"
	assert_eq "$in/a.png" "$("$conv" "$in/a.gif" 85 png 0 1)" "gif→png"
	assert_eq "$in/a.jpg" "$("$conv" "$in/a.gif" 85 jpeg 0 1)" "gif→jpeg"

	cp "$assets/raw/base.heic" "$in/b.heic"
	assert_eq "$in/b.webp" "$("$conv" "$in/b.heic" lossless webp 0 1)" "heic→webp"
	[ "$(stat -f %z "$in/b.webp")" -gt "$(stat -f %z "$in/b.heic")" ] || bad "(前提) heic より大きい"

	# 余白を切り出したとき。向きの補正が重なっても同じ
	sips -s format jpeg -s formatOptions 0 "$assets/raw/base.png" --out "$in/c.jpg" >/dev/null 2>&1
	for n in 1 6; do
		make_orientation_sandbox "$case_dir/bin" "$n"
		assert_eq "LARGER" "$("$case_dir/bin/convert.sh" "$in/c.jpg" lossless webp 1 1)" "(前提) 向き $n 余白なし"
		make_orientation_sandbox "$case_dir/bin" "$n" "10 10 200 100 240 135"
		assert_eq "$in/c.webp" "$("$case_dir/bin/convert.sh" "$in/c.jpg" lossless webp 1 1)" "向き $n 余白あり"
		rm -f "$in/c.webp"
	done
}

# 透過のある画像を JPEG にしたら、元ファイルを残すこと。判定そのものは bundle.sh が
# 実物の Trim で見る。
case_transparent_to_jpeg() {
	local answer bin="$case_dir/bin" fmt
	mkdir -p "$case_dir/in"
	cp "$assets/base.png" "$assets/base.tiff" "$case_dir/in/"
	make_transparency_sandbox() {
		# <--transparent の答え> [終了コード]
		make_trim_sandbox "$bin"
		cat >"$bin/Trim" <<STUB
#!/bin/sh
case "\$1" in
--inspect) echo "1 OK" ;;
--transparent) echo "$1"; exit ${2:-0} ;;
*) echo "NONE" ;;
esac
STUB
	}
	make_transparency_sandbox TRANSPARENT
	assert_eq "KEEP:$case_dir/in/base.jpg" "$("$bin/convert.sh" "$case_dir/in/base.png" 85 jpeg)" "透過あり"
	rm -f "$case_dir/in/base.jpg"
	make_transparency_sandbox OPAQUE
	assert_eq "$case_dir/in/base.jpg" "$("$bin/convert.sh" "$case_dir/in/base.png" 85 jpeg)" "透過なし"
	rm -f "$case_dir/in/base.jpg"
	for answer in "" "TRANSPARENT x" "NONE" "1 OK"; do
		make_transparency_sandbox "$answer"
		assert_eq "FAIL:元の画像を確かめられない" \
			"$("$bin/convert.sh" "$case_dir/in/base.png" 85 jpeg)" "[$answer]"
	done
	make_transparency_sandbox OPAQUE 1
	assert_eq "FAIL:元の画像を確かめられない" \
		"$("$bin/convert.sh" "$case_dir/in/base.png" 85 jpeg)" "異常終了"
	assert_dir_exactly "$case_dir/in" base.png base.tiff
	# 透過を保てる形式では調べない
	for fmt in webp $avif_out png; do
		assert_prefix "$case_dir/in/base" "$("$bin/convert.sh" "$case_dir/in/base.tiff" 85 "$fmt")" "tiff→$fmt"
	done
}

# 元ファイルの更新日時を引き継ぐこと。引き継げなくても変換は成功のまま。
case_modification_time_is_kept() {
	local fmt out want
	setup base.tiff
	touch -t 202001020304.05 "$case_dir/base.tiff"
	want=$(stat -f %m "$case_dir/base.tiff")
	make_inspect_sandbox "$case_dir/bin" "1 MULTIPLE"
	for fmt in webp $avif_out jpeg png; do
		out=$("$conv" "$case_dir/base.tiff" 85 "$fmt")
		assert_eq "$want" "$(stat -f %m "$out")" "$fmt"
		out=$("$case_dir/bin/convert.sh" "$case_dir/base.tiff" 85 "$fmt")
		assert_prefix "KEEP:" "$out" "$fmt (元を残す)"
		assert_eq "$want" "$(stat -f %m "${out#KEEP:}")" "$fmt (元を残す)"
	done
	mkdir -p "$case_dir/stub"
	printf '#!/bin/sh\necho error >&2\nexit 1\n' >"$case_dir/stub/touch"
	chmod +x "$case_dir/stub/touch"
	assert_eq "$case_dir/base-2.webp" \
		"$(PATH="$case_dir/stub:$PATH" "$conv" "$case_dir/base.tiff" 85)" "touch の失敗"
}

# 動く GIF が動く WebP になり、出力の検証で誤って弾かれないこと。
case_animated_gif_to_webp() {
	mkdir -p "$case_dir"
	make_tiny_gif "$case_dir/anim.gif"
	assert_eq "$case_dir/anim.webp" "$("$conv" "$case_dir/anim.gif" 85)" "出力パス"
	assert_eq "2" "$(webpmux -info "$case_dir/anim.webp" 2>/dev/null |
		awk -F': ' '/Number of frames/ {print $2}')" "フレーム数"
}

# パスに sips の表示と同じ文字列が入っていても、読めない出力を成功と誤認しないこと
case_broken_output_with_misleading_path() {
	local d="$case_dir/  format: webp" out
	mkdir -p "$d"
	cp "$assets/base.png" "$d/  pixelWidth: 9.png"
	out=$("$conv" "$d/  pixelWidth: 9.png" 85)
	assert_eq "$d/  pixelWidth: 9.webp" "$out" "(前提) 正常なら変換できる"
	make_encoder_stub "$case_dir/bin" cwebp garbage
	out=$(PATH="$case_dir/bin:$PATH" "$conv" "$d/  pixelWidth: 9.png" 85 2>/dev/null)
	assert_prefix "FAIL:" "$out" "壊れた出力"
	assert_dir_exactly "$d" "  pixelWidth: 9.png" "  pixelWidth: 9.webp"
}

# 同じ出力名を狙う入力が同じディレクトリにある場合、採番で退避すること
case_output_name_collision() {
	setup base.png base.tiff
	local first second
	first=$("$conv" "$case_dir/base.png" 85)
	second=$("$conv" "$case_dir/base.tiff" 85)
	assert_eq "$case_dir/base.webp" "$first" "1 件目の出力パス"
	assert_eq "$case_dir/base-1.webp" "$second" "2 件目の出力パス"
	assert_image "$case_dir/base.webp" webp
	assert_image "$case_dir/base-1.webp" webp
	assert_dir_exactly "$case_dir" base.png base.tiff base.webp base-1.webp
}

# 同じ入力を多重に並列変換しても、出力名が衝突せず残骸も出ないこと。
# 採番は noclobber による予約で守られている。ここが崩れると、複数の
# プロセスが同じ名前を掴んで変換結果を上書きし合う。
case_parallel_same_input() {
	setup base.png
	local out_list uniq total zero webps
	out_list="$case_dir/stdout.txt"
	mkdir -p "$case_dir/outs"
	# 60 プロセスの stdout を 1 つのファイルへ束ねない。行が混ざったとき、
	# それを convert.sh の採番のバグと見分けられなくなるため。
	# (子プロセスの bash が展開する位置引数なので、シングルクォートは意図的)
	# shellcheck disable=SC2016
	seq 1 60 | xargs -P 12 -I{} /bin/bash -c \
		'"$1" "$2" 85 >"$3/{}"' _ "$conv" "$case_dir/base.png" "$case_dir/outs"
	cat "$case_dir"/outs/* >"$out_list"
	total=$(grep -c . "$out_list")
	assert_eq "60" "$total" "出力の行数"
	if grep -qE '^(FAIL|SKIP)' "$out_list"; then
		bad "並列変換に失敗した行がある: $(grep -E '^(FAIL|SKIP)' "$out_list" | head -1)"
	fi
	uniq=$(sort -u "$out_list" | grep -c .)
	assert_eq "60" "$uniq" "ユニークな出力パスの数"
	webps=$(find "$case_dir" -name '*.webp' | grep -c .)
	assert_eq "60" "$webps" "生成された webp の数"
	zero=$(find "$case_dir" -name '*.webp' -size 0 | grep -c . || true)
	assert_eq "0" "$zero" "0 バイトの残骸の数"
}

# 余白トリムを有効にしても、Trim バイナリが無いソースツリーでは
# 契約が変わらないこと (トリムできない事情はすべて「付けない」に倒れる)。
case_trim_flag_without_binary() {
	setup base.png base.webp
	if [ -x "$repo/Trim" ]; then
		bad "リポジトリに Trim バイナリがある。このケースの前提が崩れている"
		return 0
	fi
	out=$("$conv" "$case_dir/base.png" 85 webp 1)
	assert_eq "$case_dir/base-1.webp" "$out" "トリム有効でも通常どおり変換する"
	assert_image "$case_dir/base-1.webp" webp
	assert_eq "SKIP" "$("$conv" "$case_dir/base.webp" 85 webp 1)" "同形式はトリムできなければ SKIP"
}

# 書き込めないディレクトリでは、変換を試みずに理由を返すこと
case_readonly_directory() {
	if [ "$(id -u)" -eq 0 ]; then
		# root では権限の判定が素通りするので確かめられない
		return 0
	fi
	setup base.png
	chmod 555 "$case_dir"
	assert_eq "FAIL:書き込み権限なし" "$("$conv" "$case_dir/base.png" 85)" "書き込み権限なし"
	chmod u+w "$case_dir"
	assert_dir_exactly "$case_dir" base.png
}

# ------------------------------------------------------ ケース (run.sh 層)
#
# ここから下は run.sh の契約を見る。stdout のサマリ行と作業ディレクトリの
# 中身は AppleScript 側の分岐が依存していて、崩れると「失敗したファイルを
# 削除する」事故になる。

# サマリ行の形。成功・SKIP・失敗が混ざった状態で、各行が契約どおりに
# 出ているかをまとめて見る。
case_run_summary_shape() {
	setup base.png base.jpg base.webp
	local out list
	out="$case_dir/out.txt"
	echo bad >"$case_dir/broken.png"
	mklist "$case_dir/in.list" \
		"$case_dir/base.png" "$case_dir/base.jpg" "$case_dir/base.webp" \
		"$case_dir/broken.png" "$case_dir/no-such-file.png"
	"$repo/run.sh" "$case_dir/in.list" 85 1 "$case_dir/wd" >"$out" 2>"$case_dir/err.txt"

	assert_eq "1" "$(sum_lines "$out" TMP)" "TMP は 1 行"
	assert_eq "$case_dir/wd" "$(sum "$out" TMP)" "TMP は渡した作業ディレクトリ"
	assert_eq "1" "$(sum_lines "$out" CONVERTED)" "CONVERTED は 1 行"
	assert_eq "1" "$(sum_lines "$out" SKIPPED)" "SKIPPED は 1 行"
	assert_eq "1" "$(sum_lines "$out" UNPROCESSED)" "UNPROCESSED は 1 行"
	assert_eq "2" "$(sum "$out" CONVERTED)" "変換できた件数"
	assert_eq "1" "$(sum "$out" SKIPPED)" "対象外の件数"
	assert_eq "0" "$(sum "$out" UNPROCESSED)" "未処理の件数"
	# 壊れたファイルと存在しないパスで 1 行ずつ
	assert_eq "2" "$(sum_lines "$out" FAIL)" "FAIL の行数"
	# FAIL はタブ区切り 3 フィールドで、2 番目はファイル名 (パスではない)
	assert_eq "3" "$(awk -F'\t' '$1 == "FAIL" {print NF; exit}' "$out")" "FAIL のフィールド数"
	assert_eq "broken.png no-such-file.png" \
		"$(awk -F'\t' '$1 == "FAIL" {print $2}' "$out" | sort | tr '\n' ' ' | sed 's/ $//')" \
		"FAIL のファイル名"
	if awk -F'\t' '$1 == "FAIL" && $3 == "" {found = 1} END {exit !found}' "$out"; then
		bad "理由が空の FAIL 行がある"
	fi

	# LIST は成功した「元ファイル」を NUL 区切りで並べたもの。
	# 変換後のパス (.webp) が入っていたら、呼び出し側が変換結果をゴミ箱へ送る。
	assert_eq "1" "$(sum_lines "$out" LIST)" "LIST は 1 行"
	list=$(sum "$out" LIST)
	assert_eq "base.jpg base.png " "$(nul_paths "$list" basename)" "LIST の中身は元ファイル"
	assert_eq "0" "$(sum_lines "$out" RENAME)" "リネーム対象が無ければ RENAME は出ない"
	assert_eq "0" "$(sum_lines "$out" KEPT)" "元を残すものが無ければ KEPT は出ない"
	assert_eq "1" "$(sum_lines "$out" ERRLOG)" "ERRLOG は 1 行"
	assert_summary_only "$out"
	assert_eq "" "$(cat "$case_dir/err.txt")" "stderr に何も出ない"
}

# BYTES は変換できたファイルだけの合計。対象外・失敗・未処理のサイズは混ざらない。
case_run_bytes_counts_only_converted() {
	setup base.png base.webp
	local out want
	out="$case_dir/out.txt"
	cp "$assets/base.jpg" "$case_dir/日本 語.jpg"
	echo bad >"$case_dir/broken.png"
	mklist "$case_dir/in.list" "$case_dir/base.png" "$case_dir/日本 語.jpg" \
		"$case_dir/base.webp" "$case_dir/broken.png"
	"$repo/run.sh" "$case_dir/in.list" 85 0 "$case_dir/wd" >"$out" 2>/dev/null
	assert_eq "2" "$(sum "$out" CONVERTED)" "(前提) 変換できた件数"
	# base.webp は入力にもあるので、base.png の出力は base-1.webp になる
	want="$(($(stat -f %z "$case_dir/base.png") + $(stat -f %z "$case_dir/日本 語.jpg")))"
	want="$want"$'\t'"$(($(stat -f %z "$case_dir/base-1.webp") + $(stat -f %z "$case_dir/日本 語.webp")))"
	assert_eq "BYTES"$'\t'"$want" "$(grep '^BYTES' "$out")" "BYTES 行"
}

# 元ファイルを残すべきもの (KEEP:) が LIST に載らないこと。載るとゴミ箱へ送られる。
# 前後のファイルの扱いにも影響しないこと。
case_run_kept_not_in_list() {
	mkdir -p "$case_dir/bin" "$case_dir/src"
	local out="$case_dir/out.txt" n
	cp "$repo/run.sh" "$case_dir/bin/run.sh"
	cat >"$case_dir/bin/convert.sh" <<'STUB'
#!/bin/bash
out="${1%.*}.webp"
case "$1" in
*/keep*) echo kept >"$out"; echo "KEEP:$out" ;;
*/zero*) : >"$out"; echo "KEEP:$out" ;;
*/gone*) echo "KEEP:$out" ;;
*/none*) echo "KEEP:" ;;
*) echo made! >"$out"; echo "$out" ;;
esac
STUB
	chmod +x "$case_dir/bin/convert.sh"
	for n in keep1 a keep2 zero gone none b; do echo "source" >"$case_dir/src/$n.png"; done
	mklist "$case_dir/in.list" "$case_dir/src/keep1.png" "$case_dir/src/a.png" \
		"$case_dir/src/keep2.png" "$case_dir/src/zero.png" "$case_dir/src/gone.png" \
		"$case_dir/src/none.png" "$case_dir/src/b.png"
	"$case_dir/bin/run.sh" "$case_dir/in.list" 85 1 "$case_dir/wd" >"$out" 2>"$case_dir/err.txt"
	assert_eq "4" "$(sum "$out" CONVERTED)" "変換できた件数 (残すものも含む)"
	assert_eq "2" "$(sum "$out" KEPT)" "元を残す件数"
	assert_eq "a.png b.png " "$(nul_paths "$(sum "$out" LIST)" basename)" "LIST の中身"
	assert_eq "BYTES"$'\t'"14"$'\t'"12" "$(grep '^BYTES' "$out")" "BYTES は LIST の分だけ"
	assert_eq "gone.png none.png zero.png" \
		"$(awk -F'\t' '$1 == "FAIL" {print $2}' "$out" | sort | tr '\n' ' ' | sed 's/ $//')" "出力が無い・空のもの"
	assert_summary_only "$out"

	# 残すものしか無ければ、ゴミ箱へ送る行は 1 つも出ない
	mklist "$case_dir/in.list" "$case_dir/src/keep1.png" "$case_dir/src/keep2.png"
	"$case_dir/bin/run.sh" "$case_dir/in.list" 85 1 "$case_dir/wd2" >"$out" 2>>"$case_dir/err.txt"
	assert_eq "2 2" "$(sum "$out" CONVERTED) $(sum "$out" KEPT)" "[全件] 件数"
	assert_eq "0" "$(grep -cE '^(LIST|BYTES|RENAME|FAIL)' "$out")" "[全件] LIST などは出ない"
	assert_eq "" "$(cat "$case_dir/err.txt")" "stderr に何も出ない"
}

# 大きくなるので捨てたもの (LARGER) は、変換にも失敗にも数えず、LIST にも載せない。
# 載るとゴミ箱へ送られ、出力も元も無くなる。
case_run_larger_not_in_list() {
	mkdir -p "$case_dir/bin" "$case_dir/src"
	local out="$case_dir/out.txt" n
	cp "$repo/run.sh" "$case_dir/bin/run.sh"
	cat >"$case_dir/bin/convert.sh" <<'STUB'
#!/bin/bash
out="${1%.*}.webp"
case "$1" in
*/larger*) echo LARGER ;;
*/keep*) echo kept >"$out"; echo "KEEP:$out" ;;
*/fail*) echo "FAIL:x" ;;
*) echo made! >"$out"; echo "$out" ;;
esac
STUB
	chmod +x "$case_dir/bin/convert.sh"
	for n in larger1 a keep larger2 fail; do echo "source" >"$case_dir/src/$n.png"; done
	mklist "$case_dir/in.list" "$case_dir/src/larger1.png" "$case_dir/src/a.png" \
		"$case_dir/src/keep.png" "$case_dir/src/larger2.png" "$case_dir/src/fail.png"
	"$case_dir/bin/run.sh" "$case_dir/in.list" 85 1 "$case_dir/wd" >"$out" 2>/dev/null
	assert_eq "2 1 2 0" "$(sum "$out" CONVERTED) $(sum "$out" KEPT) $(sum "$out" LARGER) $(sum "$out" SKIPPED)" "件数"
	assert_eq "a.png " "$(nul_paths "$(sum "$out" LIST)" basename)" "LIST の中身"
	assert_eq "BYTES"$'\t'"7"$'\t'"6" "$(grep '^BYTES' "$out")" "BYTES は LIST の分だけ"
	assert_eq "1" "$(sum_lines "$out" FAIL)" "FAIL の行数"
	assert_summary_only "$out"

	mklist "$case_dir/in.list" "$case_dir/src/larger1.png"
	"$case_dir/bin/run.sh" "$case_dir/in.list" 85 1 "$case_dir/wd2" >"$out" 2>/dev/null
	assert_eq "0 1" "$(sum "$out" CONVERTED) $(sum "$out" LARGER)" "[全件] 件数"
	assert_eq "0" "$(grep -cE '^(LIST|BYTES|RENAME|FAIL)' "$out")" "[全件] LIST などは出ない"
	mklist "$case_dir/in.list" "$case_dir/src/a.png"
	"$case_dir/bin/run.sh" "$case_dir/in.list" 85 1 "$case_dir/wd3" >"$out" 2>/dev/null
	assert_eq "0" "$(sum_lines "$out" LARGER)" "無ければ LARGER は出ない"
}

# 第 7 引数が convert.sh まで届くこと。既定では大きくなっても変換し、LIST に載せる。
case_run_skip_larger_arg() {
	local out="$case_dir/out.txt" in="$case_dir/in" arg before after
	mkdir -p "$in"
	make_tiny_gif "$in/a.gif"
	mklist "$case_dir/in.list" "$in/a.gif"
	"$repo/run.sh" "$case_dir/in.list" 85 1 "$case_dir/wd1" webp 0 1 >"$out" 2>/dev/null
	assert_eq "0 1 0" "$(sum "$out" CONVERTED) $(sum "$out" LARGER) $(sum_lines "$out" LIST)" "[1]"
	assert_dir_exactly "$in" a.gif

	for arg in "" on; do
		rm -rf "$in/a.webp" "$case_dir/wd"
		"$repo/run.sh" "$case_dir/in.list" 85 1 "$case_dir/wd" webp 0 "$arg" >"$out" 2>/dev/null
		assert_eq "1 0" "$(sum "$out" CONVERTED) $(sum_lines "$out" LARGER)" "[$arg] 件数"
		assert_eq "a.gif " "$(nul_paths "$(sum "$out" LIST)" basename)" "[$arg] LIST の中身"
		IFS=$'\t' read -r _ before after <<<"$(grep '^BYTES' "$out")"
		[ "${after:-0}" -gt "${before:-0}" ] || bad "[$arg] BYTES が増加になっていない"
	done
}

# 一部でもサイズを取れなければ BYTES を出さない。件数と LIST には影響しないこと。
case_run_bytes_omitted_when_unreadable() {
	mkdir -p "$case_dir/bin" "$case_dir/src"
	local out
	out="$case_dir/out.txt"
	cp "$repo/run.sh" "$case_dir/bin/run.sh"
	# b だけ、変換後に元ファイルが消えるスタブ
	cat >"$case_dir/bin/convert.sh" <<'STUB'
#!/bin/bash
echo made >"${1%.*}.webp"
case "$1" in */b.png) rm -f "$1" ;; esac
echo "${1%.*}.webp"
STUB
	chmod +x "$case_dir/bin/convert.sh"
	cp "$assets/base.png" "$case_dir/src/a.png"
	cp "$assets/base.png" "$case_dir/src/b.png"
	mklist "$case_dir/in.list" "$case_dir/src/a.png" "$case_dir/src/b.png"
	"$case_dir/bin/run.sh" "$case_dir/in.list" 85 1 "$case_dir/wd" >"$out" 2>"$case_dir/err.txt"
	assert_eq "2" "$(sum "$out" CONVERTED)" "変換できた件数"
	assert_eq "1" "$(sum_lines "$out" LIST)" "LIST は出る"
	assert_eq "0" "$(sum_lines "$out" BYTES)" "BYTES は出ない"

	# 3 GB (中身の無いスパースファイル)。合計が指数表記や負の数にならないこと。
	dd if=/dev/zero of="$case_dir/src/a.png" bs=1 count=0 seek=3221225472 2>/dev/null
	mklist "$case_dir/in.list" "$case_dir/src/a.png"
	"$case_dir/bin/run.sh" "$case_dir/in.list" 85 1 "$case_dir/wd2" >"$out" 2>>"$case_dir/err.txt"
	assert_eq "BYTES"$'\t'"3221225472"$'\t'"5" "$(grep '^BYTES' "$out")" "大きなファイル"
	assert_eq "" "$(cat "$case_dir/err.txt")" "stderr に何も出ない"
}

# 通知に出すサイズの文言。Dropvert.applescript のハンドラを直接呼ぶ。
case_applescript_size_text() {
	local got
	osacompile -o "$case_dir/d.scpt" "$repo/Dropvert.applescript"
	got=$(osascript - "$case_dir/d.scpt" <<'OSA'
on run argv
	set d to load script POSIX file (item 1 of argv)
	set r to {}
	repeat with p in {{"48200000", "8400000"}, {"1000", "1123"}, {"1000", "1000"}, {"100000", "99999"}, {"999949", "999"}, {"999950", "999"}, {"100000000", "10"}, {"536870912", "5000000000"}, {"5000000000", "700000000000"}, {"100", "100000"}, {"0", "5"}, {"x", "5"}}
		set end of r to d's sizeText(item 1 of p, item 2 of p)
	end repeat
	set AppleScript's text item delimiters to linefeed
	return r as text
end run
OSA
	)
	assert_eq "48.2 MB → 8.4 MB（82.6%削減）
1.0 KB → 1.1 KB（12.3%増加）
1.0 KB → 1.0 KB（増減なし）
100.0 KB → 100.0 KB（増減なし）
999.9 KB → 999 B（99.9%削減）
1.0 MB → 999 B（99.9%削減）
100.0 MB → 10 B（99.9%削減）
536.9 MB → 5.0 GB（831.3%増加）
5.0 GB → 700.0 GB（13900%増加）
100 B → 100.0 KB（99900%増加）" "$got" "サイズの文言 (不正な値は空)"
}

# AVIF を書き出せない macOS で変換を始めずに案内するための判定。
case_applescript_can_write_avif() {
	local want=true
	[ -n "$avif_out" ] || want=false
	osacompile -o "$case_dir/d.scpt" "$repo/Dropvert.applescript"
	assert_eq "$want" "$(osascript -e "(load script POSIX file \"$case_dir/d.scpt\")'s canWriteAvif()")" "AVIF を書き出せるか"
}

# 設定の読み出し。Dropvert.applescript の loadSettings を直接呼ぶ。
# 保存先はケースのディレクトリに作る plist へ差し替え、利用者の設定は読み書きしない
# (defaults はドメイン名の代わりに plist の絶対パスを受け取れる)。
case_applescript_load_settings() {
	local got n=0 row key val i
	local -a vals
	local keys=(quality format originalAction trimPadding skipLarger showResult)
	# 1 行が 1 件。列は keys の順で、- は未設定。
	local rows=(
		"- - - - - -"
		"70 avif keep on on on"
		"0 jpeg trash off off off"
		"100 png keep on on off"
		"lossless webp keep on off on"
		"LOSSLESS webp keep on - -"
		"999 bogus nonsense yes yes yes"
		"-1 tiff delete 1 1 1"
		"85.5 avif keep on on -"
		"101 avif keep on - on"
		"０ avif keep on - -"
		"070 avif keep on - -"
		"abc - keep - - -"
	)
	osacompile -o "$case_dir/d.scpt" "$repo/Dropvert.applescript"
	for row in "${rows[@]}"; do
		n=$((n + 1))
		read -r -a vals <<<"$row"
		for i in "${!keys[@]}"; do
			key=${keys[$i]}
			val=${vals[$i]}
			[ "$val" = "-" ] && continue
			defaults write "$case_dir/prefs$n.plist" "$key" -string "$val"
		done
	done
	# $( ) の中に置かないこと。bash 3.2 は $( ) の中のヒアドキュメントの ' も数えるため、
	# d's のような書き方が奇数個あると構文エラーになる。
	osascript - "$case_dir/d.scpt" "$case_dir/prefs" "$n" >"$case_dir/got.txt" <<'OSA'
on run argv
	set d to load script POSIX file (item 1 of argv)
	set r to {}
	repeat with i from 1 to (item 3 of argv) as integer
		set d's prefsDomain to (item 2 of argv) & i & ".plist"
		set s to d's loadSettings()
		set end of r to (quality of s) & " " & (fmt of s) & " " & (orig of s) & " " & (trim of s) & " " & (skipLarger of s) & " " & (showResult of s)
	end repeat
	set AppleScript's text item delimiters to linefeed
	return r as text
end run
OSA
	got=$(cat "$case_dir/got.txt")
	assert_eq "85 webp trash off off off
70 avif keep on on on
0 jpeg trash off off off
100 png keep on on off
lossless webp keep on off on
lossless webp keep on off off
85 webp trash off off off
85 webp trash off off off
85 avif keep on on off
85 avif keep on off on
85 avif keep on off off
85 avif keep on off off
85 webp keep off off off" "$got" "読み出した設定 (不正な値と未設定は既定値)"
	# 読むだけで書き戻さないこと。設定を触っていない利用者の plist を作らないため。
	[ ! -e "$case_dir/prefs1.plist" ] || bad "未設定なのに plist が作られている"
	assert_eq "999" "$(defaults read "$case_dir/prefs7.plist" quality)" "不正な値を書き換えない"
}

# 成功が 0 件なら LIST 行そのものが出ないこと
case_run_no_success_no_list() {
	setup base.webp
	local out
	out="$case_dir/out.txt"
	mklist "$case_dir/in.list" "$case_dir/base.webp"
	"$repo/run.sh" "$case_dir/in.list" 85 1 "$case_dir/wd" >"$out" 2>/dev/null
	assert_eq "0" "$(sum "$out" CONVERTED)" "変換できた件数"
	assert_eq "1" "$(sum "$out" SKIPPED)" "対象外の件数"
	assert_eq "0" "$(sum_lines "$out" LIST)" "LIST は出ない"
	assert_eq "0" "$(sum_lines "$out" BYTES)" "BYTES は出ない"
	assert_summary_only "$out"
}

# 作業ディレクトリの契約。results/ の件数は進行度表示が数えているので、
# 「完了した件数」と一致していなければならない。
case_run_workdir_contract() {
	setup base.png base.jpg base.webp
	local out wd done_count
	out="$case_dir/out.txt"
	wd="$case_dir/wd"
	echo bad >"$case_dir/broken.png"
	mklist "$case_dir/in.list" \
		"$case_dir/base.png" "$case_dir/base.jpg" \
		"$case_dir/base.webp" "$case_dir/broken.png"
	"$repo/run.sh" "$case_dir/in.list" 85 0 "$wd" >"$out" 2>/dev/null

	if [ ! -e "$wd/exit" ]; then
		bad "exit が作られていない (呼び出し側の待ちループが抜けられない)"
	fi
	done_count=$(count_files "$wd/results")
	assert_eq "4" "$done_count" "results/ の件数 = 完了件数"
	assert_eq "4" "$(count_files "$wd/inputs")" "inputs/ の件数 = 入力件数"
	assert_eq "4" "$(count_files "$wd/errors")" "errors/ の件数 = 入力件数"
	# parts/ から results/ へ mv し切っていること。残っていると
	# results/ が「開始した件数」ではなく途中の数を指してしまう。
	assert_eq "0" "$(count_files "$wd/parts")" "parts/ に残骸が無い"
}

# 早い段階で return する経路でも exit が残ること (trap の担保)
case_run_exit_is_always_created() {
	: >"$case_dir/empty.list"
	"$repo/run.sh" "$case_dir/empty.list" 85 1 "$case_dir/wd-empty" >/dev/null 2>&1
	if [ ! -e "$case_dir/wd-empty/exit" ]; then
		bad "空リストのとき exit が作られていない"
	fi
	"$repo/run.sh" "$case_dir/nope.list" 85 1 "$case_dir/wd-missing" >/dev/null 2>&1
	if [ ! -e "$case_dir/wd-missing/exit" ]; then
		bad "リストが無いとき exit が作られていない"
	fi
}

case_run_empty_list() {
	local out name
	out="$case_dir/out.txt"
	# 0 バイトのリストと、空行だけのリスト。どちらも 0 件として扱う。
	: >"$case_dir/empty.list"
	printf '\n\n\n' >"$case_dir/blank.list"
	for name in empty blank; do
		"$repo/run.sh" "$case_dir/$name.list" 85 1 "$case_dir/wd-$name" >"$out" 2>/dev/null
		assert_eq "0" "$(sum "$out" CONVERTED)" "[$name] CONVERTED"
		assert_eq "0" "$(sum "$out" SKIPPED)" "[$name] SKIPPED"
		assert_eq "0" "$(sum "$out" UNPROCESSED)" "[$name] UNPROCESSED"
		assert_eq "0" "$(sum_lines "$out" LIST)" "[$name] LIST は出ない"
		assert_eq "0" "$(sum_lines "$out" FAIL)" "[$name] FAIL は出ない"
		assert_summary_only "$out"
	done
}

# 入力リストが見つからない経路。ここだけは CONVERTED / SKIPPED /
# UNPROCESSED が出ない (run.sh が TMP と FAIL だけ出して終わる)。
# AppleScript 側が 3 つのカウンタを 0 で初期化してからパースするので実害は
# 無い。現行の挙動をそのまま固定する。
case_run_missing_list() {
	local out status
	out="$case_dir/out.txt"
	status=0
	"$repo/run.sh" "$case_dir/nope.list" 85 1 "$case_dir/wd" >"$out" 2>/dev/null || status=$?
	assert_eq "0" "$status" "終了コード (呼び出し側は落ちない前提)"
	assert_eq "1" "$(sum_lines "$out" TMP)" "TMP は 1 行"
	assert_eq "1" "$(sum_lines "$out" FAIL)" "FAIL は 1 行"
	assert_eq "入力リストが見つからない" \
		"$(awk -F'\t' '$1 == "FAIL" {print $3; exit}' "$out")" "FAIL の理由"
	assert_eq "0" "$(sum_lines "$out" LIST)" "LIST は出ない"
	assert_summary_only "$out"
}

# 起動前に cancel を置くと、1 件も変換せずに全件 UNPROCESSED になること
case_run_cancel_before_start() {
	setup base.png base.jpg
	local out wd
	out="$case_dir/out.txt"
	wd="$case_dir/wd"
	mkdir -p "$wd"
	: >"$wd/cancel"
	mklist "$case_dir/in.list" "$case_dir/base.png" "$case_dir/base.jpg"
	"$repo/run.sh" "$case_dir/in.list" 85 1 "$wd" >"$out" 2>/dev/null

	assert_eq "0" "$(sum "$out" CONVERTED)" "変換できた件数"
	assert_eq "0" "$(sum "$out" SKIPPED)" "対象外の件数"
	assert_eq "2" "$(sum "$out" UNPROCESSED)" "未処理の件数"
	assert_eq "0" "$(sum_lines "$out" LIST)" "LIST は出ない"
	# 未着手のファイルは変換もされない (出力が 1 つも増えていない)
	assert_dir_exactly "$case_dir" base.png base.jpg in.list out.txt wd
	assert_summary_only "$out"
}

# 途中で cancel を置くと、着手済みだけが CONVERTED / LIST に入り、
# 未着手は変換されずに UNPROCESSED へ回ること。
# 実際の変換だと所要時間が読めないので、待ち時間が決まっている
# convert.sh のスタブを使う。
case_run_cancel_midway() {
	mkdir -p "$case_dir/bin" "$case_dir/src"
	local out wd i waited converted unprocessed outputs
	out="$case_dir/out.txt"
	wd="$case_dir/wd"
	# 0.3 秒かけて「変換」し、出力のパスを返すスタブ
	cat >"$case_dir/bin/convert.sh" <<'STUB'
#!/bin/bash
sleep 0.3
out="${1%.*}.webp"
echo made >"$out"
echo "$out"
STUB
	chmod +x "$case_dir/bin/convert.sh"
	cp "$repo/run.sh" "$case_dir/bin/run.sh"

	i=1
	: >"$case_dir/in.list"
	while [ "$i" -le 6 ]; do
		cp "$assets/base.png" "$case_dir/src/f$i.png"
		echo "$case_dir/src/f$i.png" >>"$case_dir/in.list"
		i=$((i + 1))
	done

	"$case_dir/bin/run.sh" "$case_dir/in.list" 85 1 "$wd" >"$out" 2>/dev/null &
	# 1 件目が終わったら cancel を置く。results/ が「完了した件数」を
	# 表しているからこの手順が成り立つ (作業ディレクトリの契約そのもの)。
	waited=0
	while [ "$(count_files "$wd/results")" -lt 1 ]; do
		sleep 0.1
		waited=$((waited + 1))
		if [ "$waited" -gt 200 ]; then
			bad "20 秒待っても results/ が増えなかった"
			break
		fi
	done
	# results/ が「開始した件数」ではなく「完了した件数」であることを、
	# 走っている最中に確かめる。並列度 1 でスタブは 0.3 秒かけるので、
	# 2 件目は着手済みでも出力はまだ書いていない。ここが 1 でなければ
	# 進捗ウィンドウの「N / 全件」が着手数を指していることになる。
	assert_eq "1" "$(find "$case_dir/src" -name '*.webp' | grep -c . || true)" \
		"results/ が 1 件の時点で完了した変換も 1 件"
	: >"$wd/cancel"
	wait

	# 行そのものが出ない退行だと空になる。空のまま [ -lt ] に渡すと
	# 比較がエラーで偽になり、下の判定が黙って素通りする。
	assert_eq "1" "$(sum_lines "$out" CONVERTED)" "CONVERTED は 1 行"
	assert_eq "1" "$(sum_lines "$out" UNPROCESSED)" "UNPROCESSED は 1 行"
	converted=$(sum "$out" CONVERTED)
	unprocessed=$(sum "$out" UNPROCESSED)
	if [ "${converted:-0}" -lt 1 ]; then
		bad "着手済みが 1 件も CONVERTED になっていない"
	fi
	if [ "${unprocessed:-0}" -lt 1 ]; then
		bad "未着手が 1 件も UNPROCESSED になっていない"
	fi
	assert_eq "6" "$((converted + unprocessed + $(sum "$out" SKIPPED)))" "合計は入力件数"
	# 未着手は変換されない。スタブが作った出力の数が CONVERTED と一致する。
	outputs=$(find "$case_dir/src" -name '*.webp' | grep -c . || true)
	assert_eq "$converted" "$outputs" "変換された件数 = 生成された出力の数"
	# 中断しても、サイズは変換できた分だけの合計になる (スタブの出力は 5 バイト)
	assert_eq "BYTES"$'\t'"$((converted * $(stat -f %z "$assets/base.png")))"$'\t'"$((converted * 5))" \
		"$(grep '^BYTES' "$out")" "BYTES は変換できた分だけ"
	# 件数は NUL の数で数える。空白を含む名前でも狂わない。
	assert_eq "$converted" "$(nul_lines "$(sum "$out" LIST)" | grep -c . || true)" \
		"LIST の件数 = CONVERTED"
}

# 並列度 1 と hw.ncpu で結果が変わらないこと。
# 同じディレクトリで走らせると採番が絡むので、別の場所に同じ素材を撒く。
case_run_parallel_matches_sequential() {
	local par summary1 summary0 s
	for par in 1 0; do
		local d="$case_dir/p$par"
		mkdir -p "$d"
		cp "$assets/base.png" "$d/a.png"
		cp "$assets/base.jpg" "$d/b.jpg"
		cp "$assets/base.heic" "$d/c.heic"
		cp "$assets/base.webp" "$d/d.webp"
		echo bad >"$d/e.png"
		make_tiny_gif "$d/f.gif"
		mklist "$d/in.list" "$d/a.png" "$d/b.jpg" "$d/c.heic" "$d/d.webp" "$d/e.png" "$d/f.gif"
		"$repo/run.sh" "$d/in.list" 85 "$par" "$d/wd" webp 0 1 >"$d/out.txt" 2>/dev/null
		assert_eq "1" "$(sum "$d/out.txt" LARGER)" "(前提) 並列度 $par: 大きくなる画像"
		# TMP と LIST はパスが毎回変わるので、値ではなく件数だけを見る。
		# FAIL は理由まで比べる (並列のときだけ理由が変わる退行を捕まえる)。
		s=$(grep -E '^(CONVERTED|LARGER|SKIPPED|UNPROCESSED)'$'\t' "$d/out.txt" | sort)
		s="$s
$(awk -F'\t' '$1 == "FAIL"' "$d/out.txt" | sort)
LIST:$(nul_paths "$(sum "$d/out.txt" LIST)" basename)"
		if [ "$par" = "1" ]; then summary1=$s; else summary0=$s; fi
	done
	assert_eq "$summary1" "$summary0" "並列度 1 と hw.ncpu で結果が一致"
}

# 空白・日本語・絵文字を含む名前が LIST の NUL 区切りで壊れないこと
case_run_tricky_file_names() {
	local out list name
	out="$case_dir/out.txt"
	: >"$case_dir/in.list"
	for name in "with space.png" "日本語.png" "絵文字🎨.png"; do
		cp "$assets/base.png" "$case_dir/$name"
		echo "$case_dir/$name" >>"$case_dir/in.list"
	done
	"$repo/run.sh" "$case_dir/in.list" 85 0 "$case_dir/wd" >"$out" 2>/dev/null
	assert_eq "3" "$(sum "$out" CONVERTED)" "変換できた件数"
	list=$(sum "$out" LIST)
	assert_eq "with space.png 日本語.png 絵文字🎨.png " \
		"$(nul_paths "$list" basename)" "LIST の中身"
}

# RENAME の契約。同じ形式のまま余白だけ削ると、元ファイルが出力名を
# 占有しているので出力は採番される。呼び出し側がゴミ箱へ移したあとで
# 元の名前へ戻せるよう、run.sh は「出力パス」と「リネーム先」の組を返す。
case_run_rename_contract() {
	setup base.png
	local out sandbox renlist
	out="$case_dir/out.txt"
	sandbox="$case_dir/bin"
	make_trim_sandbox "$sandbox"
	mklist "$case_dir/in.list" "$case_dir/base.png"

	# 第 5 引数が出力形式、第 6 引数が余白トリム
	"$sandbox/run.sh" "$case_dir/in.list" 85 1 "$case_dir/wd" png 1 >"$out" 2>/dev/null

	# (前提) スタブが効いて再エンコードが起きていること。ここが 0 なら
	# 下の RENAME の判定は「出なくて当然」で素通りしてしまう。
	assert_eq "1" "$(sum "$out" CONVERTED)" "(前提) 同形式でも余白があれば変換される"
	assert_eq "1" "$(sum_lines "$out" RENAME)" "RENAME は 1 行"
	renlist=$(sum "$out" RENAME)
	# 「出力パス」「リネーム先」のペア。出力は採番されて base-1.png になる。
	assert_eq "base-1.png base.png " "$(nul_paths "$renlist" basename)" "RENAME の中身"
	assert_eq "$case_dir/base-1.png"$'\n'"$case_dir/base.png" \
		"$(nul_lines "$renlist")" "RENAME はペアで並ぶ"
	# LIST には元ファイルが入る (ゴミ箱へ移す対象)
	assert_eq "base.png " "$(nul_paths "$(sum "$out" LIST)" basename)" "LIST の中身"
	assert_summary_only "$out"

	# 拡張子の綴りだけが違う場合 (BASE.JPG → BASE.jpg)。run.sh は宛先が
	# 元ファイル自身を指すかどうかを小文字に揃えて比べている。ここを厳密一致に
	# 戻すと、採番された "-1" が付いたまま残る。
	cp "$assets/base.jpg" "$case_dir/BASE.JPG"
	mklist "$case_dir/in2.list" "$case_dir/BASE.JPG"
	"$sandbox/run.sh" "$case_dir/in2.list" 85 1 "$case_dir/wd2" jpeg 1 >"$out" 2>/dev/null
	assert_eq "1" "$(sum "$out" CONVERTED)" "(前提) 大文字の .JPG も再エンコードされる"
	assert_eq "1" "$(sum_lines "$out" RENAME)" "大文字の .JPG でも RENAME は 1 行"
	assert_eq "$case_dir/BASE-1.jpg"$'\n'"$case_dir/BASE.jpg" \
		"$(nul_lines "$(sum "$out" RENAME)")" \
		"リネーム先は元ファイルと同じ名前で拡張子だけ小文字"
}

# 名前が拡張子だけ (.png) のファイルを同じ形式のまま余白だけ削った場合も、
# ゴミ箱へ移したあとで元の名前に戻せること
case_run_rename_dotfile() {
	local out="$case_dir/out.txt"
	mkdir -p "$case_dir"
	make_trim_sandbox "$case_dir/bin"
	cp "$assets/base.png" "$case_dir/.png"
	mklist "$case_dir/in.list" "$case_dir/.png"
	"$case_dir/bin/run.sh" "$case_dir/in.list" 85 1 "$case_dir/wd" png 1 >"$out" 2>/dev/null
	assert_eq "$case_dir/.png.png"$'\n'"$case_dir/.png" \
		"$(nul_lines "$(sum "$out" RENAME)")" "RENAME の中身"
	assert_eq "$case_dir/.png" "$(nul_lines "$(sum "$out" LIST)")" "LIST の中身"
}

# フォルダは AppleScript から末尾 / 付きで渡ってくる。ファイル名を / で
# 切り出すだけだと空になり、失敗アラートに何が失敗したのか出なくなる。
case_run_folder_with_trailing_slash() {
	mkdir -p "$case_dir/フォルダ v1.0"
	local out
	out="$case_dir/out.txt"
	local want="FAIL"$'\t'"フォルダ v1.0"$'\t'"フォルダはスキップ"
	mklist "$case_dir/in.list" "$case_dir/フォルダ v1.0/" "$case_dir/フォルダ v1.0//"
	"$repo/run.sh" "$case_dir/in.list" 85 1 "$case_dir/wd" >"$out" 2>/dev/null
	assert_eq "$want"$'\n'"$want" "$(grep '^FAIL' "$out")" "FAIL 行にフォルダ名が入る"
	assert_eq "0" "$(sum_lines "$out" LIST)" "LIST は出ない"
}

# 結果を読めなかったファイルに、1 つ前のファイルの結果が流用されないこと。
# 流用されると、変換に失敗した元ファイルが成功扱いで LIST に載り、削除される。
case_run_result_does_not_leak() {
	mkdir -p "$case_dir/bin" "$case_dir/src"
	local out list
	out="$case_dir/out.txt"
	cp "$repo/run.sh" "$case_dir/bin/run.sh"
	# b だけ何も返さずに終わるスタブ
	cat >"$case_dir/bin/convert.sh" <<'STUB'
#!/bin/bash
case "$1" in */b.png) exit 0 ;; esac
echo made >"${1%.*}.webp"
echo "${1%.*}.webp"
STUB
	chmod +x "$case_dir/bin/convert.sh"
	for name in a b c; do cp "$assets/base.png" "$case_dir/src/$name.png"; done
	mklist "$case_dir/in.list" "$case_dir/src/a.png" "$case_dir/src/b.png" "$case_dir/src/c.png"
	"$case_dir/bin/run.sh" "$case_dir/in.list" 85 1 "$case_dir/wd" >"$out" 2>/dev/null
	assert_eq "2" "$(sum "$out" CONVERTED)" "変換できた件数"
	assert_eq "FAIL"$'\t'"b.png"$'\t'"変換プロセスが異常終了" "$(grep '^FAIL' "$out")" "FAIL 行"
	list=$(sum "$out" LIST)
	assert_eq "a.png c.png " "$(nul_paths "$list" basename)" "LIST に失敗したファイルが載らない"

	# 入力パスの側を読めなくなった場合。結果だけは成功を返しているので、
	# 1 つ前の入力パスが残っていると a.png が 2 回 LIST に載る。
	cat >"$case_dir/bin/convert.sh" <<STUB
#!/bin/bash
case "\$1" in */b.png) rm -f "$case_dir/wd2/inputs/0002" ;; esac
echo made >"\${1%.*}.webp"
echo "\${1%.*}.webp"
STUB
	"$case_dir/bin/run.sh" "$case_dir/in.list" 85 1 "$case_dir/wd2" >"$out" 2>"$case_dir/err.txt"
	assert_eq "2" "$(sum "$out" CONVERTED)" "[inputs 欠落] 変換できた件数"
	assert_eq "FAIL"$'\t'"-"$'\t'"入力パスを読めない" "$(grep '^FAIL' "$out")" "[inputs 欠落] FAIL 行"
	assert_eq "a.png c.png " "$(nul_paths "$(sum "$out" LIST)" basename)" "[inputs 欠落] LIST の中身"
	assert_eq "" "$(cat "$case_dir/err.txt")" "[inputs 欠落] stderr に何も出ない"
}

# 理由にタブが入っていても FAIL 行が 3 列のままであること
case_run_tab_in_reason() {
	mkdir -p "$case_dir/bin"
	setup base.png
	local out="$case_dir/out.txt"
	cp "$repo/run.sh" "$case_dir/bin/run.sh"
	printf '#!/bin/sh\nprintf "FAIL:a\\tb\\n"\n' >"$case_dir/bin/convert.sh"
	chmod +x "$case_dir/bin/convert.sh"
	mklist "$case_dir/in.list" "$case_dir/base.png"
	"$case_dir/bin/run.sh" "$case_dir/in.list" 85 1 "$case_dir/wd" >"$out" 2>/dev/null
	assert_eq "FAIL"$'\t'"base.png"$'\t'"a b" "$(grep '^FAIL' "$out")" "FAIL 行"
}

# 理由が空の FAIL: でも、失敗として数えること。数え落とすと、変換できていない
# ファイルがどこにも報告されない。
case_run_empty_reason() {
	mkdir -p "$case_dir/bin"
	setup base.png
	local out="$case_dir/out.txt"
	cp "$repo/run.sh" "$case_dir/bin/run.sh"
	printf '#!/bin/sh\necho FAIL:\n' >"$case_dir/bin/convert.sh"
	chmod +x "$case_dir/bin/convert.sh"
	mklist "$case_dir/in.list" "$case_dir/base.png"
	"$case_dir/bin/run.sh" "$case_dir/in.list" 85 1 "$case_dir/wd" >"$out" 2>/dev/null
	assert_eq "FAIL"$'\t'"base.png"$'\t'"変換失敗" "$(grep '^FAIL' "$out")" "FAIL 行"
	assert_eq "0" "$(sum "$out" CONVERTED)" "変換できた件数"
	assert_eq "0" "$(sum_lines "$out" LIST)" "LIST は出ない"
}

# 同じ形式のまま余白だけ削る経路の失敗。出力は元ファイルの隣に "-1" 付きで
# 作られ、成功ならリネームで元の名前に置き換わる。失敗時にどちらも起きないこと。
case_run_broken_trim_keeps_original() {
	local kind out before d
	out="$case_dir/out.txt"
	for kind in nonzero garbage; do
		d="$case_dir/$kind"
		mkdir -p "$d"
		cp "$assets/base.webp" "$d/base.webp"
		before=$(md5 -q "$d/base.webp")
		make_trim_sandbox "$case_dir/sandbox-$kind"
		make_encoder_stub "$case_dir/bin-$kind" cwebp "$kind"
		mklist "$case_dir/in.list" "$d/base.webp"
		PATH="$case_dir/bin-$kind:$PATH" "$case_dir/sandbox-$kind/run.sh" \
			"$case_dir/in.list" 85 1 "$case_dir/wd-$kind" webp 1 >"$out" 2>/dev/null
		assert_eq "1" "$(sum_lines "$out" FAIL)" "[$kind] FAIL は 1 行 (SKIP ではない)"
		assert_eq "0" "$(sum_lines "$out" LIST)" "[$kind] LIST は出ない"
		assert_eq "0" "$(sum_lines "$out" RENAME)" "[$kind] RENAME は出ない"
		assert_eq "$before" "$(md5 -q "$d/base.webp")" "[$kind] 元ファイル"
		assert_dir_exactly "$d" base.webp
	done
}

# 拡張子の無い "webp" という名前は、同じ形式の入力ではない。元ファイルが
# 出力名 (webp.webp) を占有していないので、リネームを頼んではいけない。
case_run_no_rename_without_extension() {
	setup base.png
	local out="$case_dir/out.txt"
	make_trim_sandbox "$case_dir/bin"
	cp "$assets/base.webp" "$case_dir/webp"
	: >"$case_dir/webp.webp"
	echo webp >"$case_dir/in.list"
	(cd "$case_dir" && ./bin/run.sh in.list 85 1 "$case_dir/wd" webp 1) >"$out" 2>/dev/null
	assert_eq "1" "$(sum "$out" CONVERTED)" "(前提) 変換される"
	assert_eq "0" "$(sum_lines "$out" RENAME)" "RENAME は出ない"
}

# 壊れた出力になった元ファイルが LIST に載らないこと (載るとゴミ箱へ送られる)
case_run_broken_output_not_in_list() {
	local kind out
	out="$case_dir/out.txt"
	for kind in nonzero garbage; do
		mkdir -p "$case_dir/$kind"
		cp "$assets/base.png" "$case_dir/$kind/a.png"
		cp "$assets/base.gif" "$case_dir/$kind/b.gif"
		make_encoder_stub "$case_dir/bin-$kind" cwebp "$kind"
		mklist "$case_dir/in.list" "$case_dir/$kind/a.png" "$case_dir/$kind/b.gif"
		PATH="$case_dir/bin-$kind:$PATH" "$repo/run.sh" "$case_dir/in.list" 85 0 "$case_dir/wd-$kind" >"$out" 2>/dev/null
		assert_eq "1" "$(sum "$out" CONVERTED)" "[$kind] 変換できた件数"
		assert_eq "1" "$(sum_lines "$out" FAIL)" "[$kind] FAIL は 1 行"
		assert_eq "b.gif " "$(nul_paths "$(sum "$out" LIST)" basename)" "[$kind] LIST の中身"
		assert_dir_exactly "$case_dir/$kind" a.png b.gif b.webp
	done
}

# 元ファイルをゴミ箱へ送る前の最後の砦。convert.sh が異常終了したり、
# 検証をすり抜けた 0 バイトの出力を返したりしたときに、run.sh が
# それを「変換成功」と数えて LIST に載せてしまうと元ファイルが失われる。
# 実際の convert.sh はここに来る前に弾くので、スタブで直接この経路を作る。
case_run_guards_before_delete() {
	mkdir -p "$case_dir/src"
	local out kind bin
	out="$case_dir/out.txt"
	cp "$assets/base.png" "$case_dir/src/a.png"
	mklist "$case_dir/in.list" "$case_dir/src/a.png"

	# silent  : 何も出さずに終わる          → 変換プロセスが異常終了
	# empty   : 0 バイトの出力のパスを返す  → 出力ファイルを確認できない
	for kind in silent empty; do
		bin="$case_dir/bin-$kind"
		mkdir -p "$bin"
		cp "$repo/run.sh" "$bin/run.sh"
		if [ "$kind" = "silent" ]; then
			printf '#!/bin/sh\nexit 0\n' >"$bin/convert.sh"
		else
			# $1 や $out はスタブの中で展開される。ここで展開させない。
			# shellcheck disable=SC2016
			printf '#!/bin/sh\nout="${1%%.*}.webp"\n: >"$out"\necho "$out"\n' >"$bin/convert.sh"
		fi
		chmod +x "$bin/convert.sh"

		"$bin/run.sh" "$case_dir/in.list" 85 1 "$case_dir/wd-$kind" >"$out" 2>/dev/null
		assert_eq "0" "$(sum "$out" CONVERTED)" "[$kind] 変換成功として数えない"
		assert_eq "1" "$(sum_lines "$out" FAIL)" "[$kind] FAIL は 1 行"
		# LIST が出ると、その中身が丸ごとゴミ箱へ送られる
		assert_eq "0" "$(sum_lines "$out" LIST)" "[$kind] LIST は出ない"
		assert_summary_only "$out"
	done
	# 元ファイルはどちらの経路でも残っている
	if [ ! -s "$case_dir/src/a.png" ]; then
		bad "元ファイルが失われた"
	fi
}

# 失敗の記録 (ERRLOG)。入力ごとにパス・理由・エラー出力が対応し、並列でも混ざらないこと。
case_run_error_log() {
	mkdir -p "$case_dir/bin"
	local out="$case_dir/out.txt" log want
	cp "$repo/run.sh" "$case_dir/bin/run.sh"
	cat >"$case_dir/bin/convert.sh" <<'STUB'
#!/bin/bash
case "$1" in
*/ok.png)
	echo "ok-noise" >&2
	echo made >"${1%.*}.webp"
	echo "${1%.*}.webp"
	exit 0
	;;
*/nonl.png) printf 'line 1\n\nline 3' >&2 ;;
*/bytes.png) printf 'a\377\376b\nafter\n' >&2 ;;
*/long.png) head -c 3000000 /dev/zero | tr '\0' x >&2 ;;
*/many.png) seq 1 100000 >&2 ;;
esac
echo "FAIL:理由 ${1##*/}"
STUB
	chmod +x "$case_dir/bin/convert.sh"
	mklist "$case_dir/in.list" "$case_dir/nonl.png" "$case_dir/ok.png" "$case_dir/日本 語.png" \
		"$case_dir/bytes.png" "$case_dir/long.png" "$case_dir/many.png"
	"$case_dir/bin/run.sh" "$case_dir/in.list" 85 4 "$case_dir/wd" >"$out" 2>"$case_dir/err.txt"
	assert_eq "1 5" "$(sum "$out" CONVERTED) $(sum_lines "$out" FAIL)" "件数"
	assert_eq "" "$(cat "$case_dir/err.txt")" "stderr に何も出ない"
	assert_summary_only "$out"
	log=$(sum "$out" ERRLOG)
	assert_eq "$case_dir/wd/errors.log" "$log" "ERRLOG の場所"
	want="出力形式: webp / 画質: 85 / 余白の削除: 0

$case_dir/nonl.png
理由: 理由 nonl.png
line 1

line 3

$case_dir/日本 語.png
理由: 理由 日本 語.png

$case_dir/bytes.png
理由: 理由 bytes.png"
	assert_eq "$want" "$(head -13 "$log")" "記録の中身 (空の出力と改行なしを含む)"
	assert_eq "1" "$(LC_ALL=C grep -cx 'after' "$log")" "不正な UTF-8 の次の行も残る"
	assert_eq "0" "$(LC_ALL=C grep -c 'ok-noise' "$log")" "成功したファイルの出力は載らない"
	assert_eq "1 0" "$(LC_ALL=C grep -cx 50 "$log") $(LC_ALL=C grep -cx 51 "$log")" "50 行で打ち切る"
	if [ "$(stat -f %z "$log")" -gt 60000 ]; then
		bad "長い 1 行が打ち切られていない"
	fi
}

# 失敗が無ければ ERRLOG を出さない。出すと前回の失敗のログが上書きされる。
case_run_error_log_absent() {
	setup base.png base.webp
	local out="$case_dir/out.txt"
	mklist "$case_dir/in.list" "$case_dir/base.png" "$case_dir/base.webp"
	"$repo/run.sh" "$case_dir/in.list" 85 1 "$case_dir/wd" >"$out" 2>/dev/null
	assert_eq "1 1" "$(sum "$out" CONVERTED) $(sum "$out" SKIPPED)" "(前提) 件数"
	assert_eq "0" "$(sum_lines "$out" ERRLOG)" "成功と対象外だけ"
	mkdir -p "$case_dir/wd2"
	: >"$case_dir/wd2/cancel"
	"$repo/run.sh" "$case_dir/in.list" 85 1 "$case_dir/wd2" >"$out" 2>/dev/null
	assert_eq "2 0" "$(sum "$out" UNPROCESSED) $(sum_lines "$out" ERRLOG)" "中止"
}

# droplet のうち、対象外の文言とログの保存。宛先はケースのディレクトリにする。
case_applescript_skip_and_log() {
	osacompile -o "$case_dir/d.scpt" "$repo/Dropvert.applescript"
	echo new >"$case_dir/src log"
	echo "old old" >"$case_dir/dest log"
	osascript - "$case_dir/d.scpt" "$case_dir" >"$case_dir/got.txt" <<'OSA'
on run argv
	set d to load script POSIX file (item 1 of argv)
	set c to item 2 of argv
	set r to {}
	repeat with f in {"webp", "avif", "jpeg", "png"}
		set end of r to d's skipText(5, contents of f)
	end repeat
	set end of r to d's saveErrorLog(c & "/src log", c & "/dest log")
	set end of r to d's saveErrorLog(c & "/none", c & "/dest log")
	set end of r to d's saveErrorLog(c & "/src log", c & "/no-dir/log")
	set AppleScript's text item delimiters to linefeed
	return r as text
end run
OSA
	assert_eq "5 件はすでに WebP
5 件はすでに AVIF
5 件はすでに JPEG
5 件はすでに PNG
true
false
false" "$(cat "$case_dir/got.txt")" "文言と、保存できたかどうか"
	assert_eq "new" "$(cat "$case_dir/dest log")" "上書きされる"
}

# ---------------------------------------------------------------- 実行

cases=(
	case_png_to_webp
	case_png_prefers_smaller_lossless
	case_png_lossless_failure_is_ignored
	case_jpeg_to_webp
	case_uppercase_jpg_to_webp
	case_tiff_to_webp
	case_gif_to_webp
	case_heic_to_webp
	case_relative_and_dotted_paths
	case_output_avif
	case_output_jpeg
	case_output_png
	case_icc_profile_is_kept
	case_quality_extremes
	case_quality_invalid
	case_skip_same_format
	case_animated_webp_is_skipped
	case_orientation_is_applied
	case_orientation_with_trim
	case_orientation_truncated_input
	case_orientation_failure
	case_orientation_none
	case_input_truncated
	case_input_inspection_unexpected
	case_multiple_images_are_kept
	case_unknown_format
	case_bad_arguments
	case_folder_is_rejected
	case_broken_file_leaves_nothing
	case_reason_unreadable
	case_reason_too_large
	case_reason_encoder_failure
	case_dotfile_name
	case_tricky_file_names
	case_broken_output_is_not_success
	case_truncated_by_failed_copy
	case_encoders_write_to_tmpdir
	case_larger_output_is_discarded
	case_larger_output_is_kept
	case_larger_output_is_converted_by_default
	case_transparent_to_jpeg
	case_modification_time_is_kept
	case_animated_gif_to_webp
	case_broken_output_with_misleading_path
	case_output_name_collision
	case_parallel_same_input
	case_trim_flag_without_binary
	case_readonly_directory
	case_run_summary_shape
	case_run_bytes_counts_only_converted
	case_run_bytes_omitted_when_unreadable
	case_run_kept_not_in_list
	case_run_larger_not_in_list
	case_run_skip_larger_arg
	case_applescript_size_text
	case_applescript_can_write_avif
	case_applescript_load_settings
	case_run_no_success_no_list
	case_run_workdir_contract
	case_run_exit_is_always_created
	case_run_empty_list
	case_run_missing_list
	case_run_cancel_before_start
	case_run_cancel_midway
	case_run_parallel_matches_sequential
	case_run_tricky_file_names
	case_run_rename_contract
	case_run_rename_dotfile
	case_run_folder_with_trailing_slash
	case_run_result_does_not_leak
	case_run_tab_in_reason
	case_run_empty_reason
	case_run_no_rename_without_extension
	case_run_broken_output_not_in_list
	case_run_broken_trim_keeps_original
	case_run_guards_before_delete
	case_run_error_log
	case_run_error_log_absent
	case_applescript_skip_and_log
)

for c in "${cases[@]}"; do
	case_name=$c
	case_dir="$work/$c"
	case_failed=0
	mkdir -p "$case_dir"
	"$c"
	if [ "$case_failed" -eq 0 ]; then
		printf 'PASS  %s\n' "$case_name"
		passes=$((passes + 1))
	else
		printf '      作業ディレクトリ: %s\n' "$case_dir"
		fails=$((fails + 1))
	fi
done

printf '\n%d passed, %d failed\n' "$passes" "$fails"
if [ "$fails" -ne 0 ]; then
	echo "調査するには DROPVERT_TEST_KEEP=1 を付けて実行してください" >&2
	exit 1
fi
