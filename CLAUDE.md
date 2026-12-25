# CLAUDE.md

このファイルは Claude Code がこのリポジトリで作業する際の指針です。

## プロジェクト概要

Dropvert は macOS 用のドラッグ&ドロップ画像コンバータです。AppleScript の droplet（`osacompile` でビルドした `.app`）と Bash スクリプト、それに設定ウィンドウ用の小さな Swift バイナリ（`Prefs.swift`）で構成されており、常駐プロセスも依存フレームワークも持ちません。

出力形式は WebP / AVIF / JPEG / PNG から選べます（デフォルトは WebP）。形式固有の記述は品質のマッピングと `case` 文の分岐に閉じ込めてください。ファイル名・プロジェクト名は形式非依存です（`convert.sh`、`Dropvert.app`）。

## 設計上の原則

この 3 点はプロジェクトの根幹であり、リファクタリングで壊してはいけません。

1. **設定を触らなくても使える** — デフォルト値だけで実用的に動く状態を保つ。設定はダブルクリック（`on run`）で開く 1 枚のウィンドウ（`Prefs.swift`）に収め、タブやセクション分けが必要になるほど項目を増やさない。保存ボタンは置かず、値を変えた瞬間に保存する。ドロップ時（`on open`）の操作は増やさない（設定画面を経由させない・変換前に確認を挟まない）。常駐プロセスや独自形式の設定ファイルは追加せず、保存先は `defaults`（`io.github.suemura.dropvert`）を使う。進行度表示は AppleScript アプレットが標準で出す進捗ウィンドウ（`progress` プロパティ）だけを使い、処理が終われば自動で消えるものに限る
2. **元ファイルの削除は必ず検証の後** — 変換コマンドが正常に終了し、出力ファイルがサイズ 0 でなく対象の形式として読めることを確認して初めてゴミ箱へ移動する。`rm` は使わず `NSFileManager` の `trashItemAtURL` を使う（「元に戻す」を残す）。変換に失敗したファイルは絶対に削除しない
3. **既存ファイルを上書きしない** — 出力名が衝突したら `-1`, `-2` … を付けて退避する

## ファイル構成と役割

- `Dropvert.applescript` — droplet 本体。`on open` でドロップを受け、入力パスを一時ファイルに書いて `run.sh` を **1 回だけ** バックグラウンドで起動し、進行度を表示しながら完了を待ち、成功分をまとめて `trash.js` に渡し、`RENAME` があれば元の名前へ戻し、結果を通知する。`on run`（ダブルクリック）は `Prefs` をバックグラウンドで起動するだけ。設定の**読み出し**はここに閉じ込め、`run.sh` / `convert.sh` からは読ませない（単体で呼んだときの再現性を保つため）。ここに変換ロジックを書かない
- `Prefs.swift` — 設定ウィンドウ。`swiftc` でビルドして `Contents/Resources/Prefs` に同梱する。設定を**書くのはここだけ**。保存ボタンは持たず、値を変えた瞬間に `defaults` へ書く。設定項目は `enum Pref` の宣言（`PopUpSpec` / `CheckSpec`）にまとまっており、項目を増やすときはそこに 1 件足してレイアウトに 1 行加える。画面に出す文言は `enum L` に集約する（**このバイナリはアプリのバンドルを持たないため `NSLocalizedString` / `.lproj` が使えない**）。変換・削除・並列制御には一切関わらない
- `run.sh` — 複数ファイルの変換を `xargs -P` で並列実行し、結果を集約するオーケストレータ。**元ファイルの削除は行わない**。stdout はタブ区切りのサマリ行のみを返す契約:
  - `TMP<TAB>作業ディレクトリ` — 必ず 1 行。呼び出し側が使い終わったら削除する
  - `CONVERTED<TAB>件数` / `SKIPPED<TAB>件数` / `UNPROCESSED<TAB>件数` — 必ず各 1 行（**入力リストが見つからないときだけは 3 行とも出ず、`TMP` と `FAIL` の 2 行で終わる**。読み手はパースの前に 0 で初期化すること）。`SKIPPED` は変換の対象外だったもの（`.webp` など）、`UNPROCESSED` は `cancel` で着手しなかったもの。利用者に見せる文言を「スキップ」と「未処理」で区別するために分けている
  - `BYTES<TAB>変換前<TAB>変換後` — 成功したファイルの合計サイズ（バイト）。成功が 1 件以上あり、**全件のサイズを取れたときのみ**。通知の表示にだけ使い、処理の判断には使わない
  - `LIST<TAB>パス` — 成功が 1 件以上のときのみ。成功した **元ファイル**のパスを NUL 区切りで並べたファイル
  - `RENAME<TAB>パス` — リネーム対象が 1 件以上のときのみ。「出力パス」と「リネーム先」のペアを NUL 区切りで並べたファイル。同じ形式のまま余白だけ削ったときのように、**元ファイルが出力名を占有していた**場合に出る。ゴミ箱へ移したあとに実行すること（元ファイルを残す設定なら実行しない）
  - `FAIL<TAB>ファイル名<TAB>理由` — 失敗 1 件につき 1 行

  第 4 引数に作業ディレクトリを渡せる（省略時は `mktemp`）。呼び出し側が進行度を見張るため。第 5 引数は出力形式（省略時 `webp`）、第 6 引数は余白トリム（省略時 `0`）で、どちらも `convert.sh` にそのまま渡す。作業ディレクトリの中身も契約の一部:
  - `results/` — 1 ファイル完了ごとに 1 件増える。数えれば完了件数になる。結果は `parts/` に書いてから `mv` するので、「開始した件数」ではなく「完了した件数」を表す
  - `cancel` — 呼び出し側が作ると、未着手のファイルを変換せず `UNPROCESSED` として終える
  - `exit` — 処理を終えると必ず作られる。呼び出し側の待ちループの終了条件
- `trash.js` — 渡されたパスを `NSFileManager` でゴミ箱へ移動する JXA スクリプト。失敗したパスを 1 行ずつ stdout に返す（**成功時は `undefined` を返して出力を 0 バイトにする**。空文字列を返すと `osascript` が改行を 1 つ出力してしまい、`xargs` の分割数だけ空行が積み上がって失敗と誤判定される）。**ここを Finder への AppleEvent に置き換えてはいけない**（下記「注意点」参照）
- `Trim.swift` — 単色で塗りつぶされた余白を測り、切り出すべき矩形を返すだけのバイナリ。`swiftc` でビルドして `Contents/Resources/Trim` に同梱する。**切り出しもエンコードも行わず、画像は読むだけ**（実際に切り出すのは `convert.sh` が呼ぶ `cwebp` と `sips`）。stdout は必ず 1 行、終了コードは常に 0:
  - `<x> <y> <w> <h> <元の幅> <元の高さ>` — 切り出すべき矩形と元画像のピクセル寸法
  - `NONE` — 削る余白が無い / 全面が単色
  - `FAIL:理由` — 画像として読めない

  元画像の寸法まで返すのは、呼び出し側が矩形の妥当性を検証できるようにするため（下記「注意点」の `sips` のクランプを参照）。判定は完全一致のみで、4 辺それぞれで基準色を取り直すため片側だけの余白も削れる
- `convert.sh` — 1 ファイルの変換のみを担う。**元ファイルの削除は行わない**（責務分離）。第 3 引数が出力形式（省略時 `webp`）、第 4 引数が余白トリム（`1` で有効、省略時 `0`）。stdout で結果を返す契約:
  - 成功 → 生成したファイルの絶対パス（拡張子は出力形式による）
  - 対象外 → `SKIP`（入力が出力形式と同じ形式のとき。`jpeg` は `.jpg` / `.jpeg` / `.jpe` を対象外とする。ただし**余白トリムが有効で削れる余白があるときは変換する** — 切り出しのための再エンコード）
  - 失敗 → `FAIL:理由`（理由は 1 行のみ）

  余白トリムが有効なとき、`Trim` に測らせた矩形を後段のエンコーダに渡す（`cwebp -crop <x> <y> <w> <h>` / `sips -c <h> <w> --cropOffset <y> <x>`）。中間ファイルは作らない。トリムできない事情（`Trim` が無い・読めない形式・余白なし・矩形が不正）はすべて「オプションを付けない」に倒し、変換の失敗には昇格させないので、上の 1 行契約は変わらない。GIF は `gif2webp` に crop が無いため対象外

  出力形式と同じ形式の入力は、削れる余白があるときだけ変換する（切り出しのための再エンコード）。この判定があるため、`Trim` の呼び出しは `SKIP` の判定より**前**に置いてある。**アニメーション WebP は同形式では常に `SKIP`** する（この経路は `sips` で PNG に中間変換するため 1 フレームに潰れ、アニメーションが失われた出力で元ファイルがゴミ箱へ行ってしまう）
- `build.sh` — `Prefs.swift` と `Trim.swift` を `swiftc` でコンパイルし、`osacompile` でアプリを生成し、`run.sh` / `convert.sh` / `trash.js` / `Prefs` / `Trim` と WebP ツール（下記「同梱している WebP ツール」）を `Contents/Resources/` にコピーし、`Info.plist` に `CFBundleIdentifier`（設定の保存先ドメイン）と `CFBundleDocumentTypes`（`public.image`）を設定し、**最後に ad-hoc 署名を付け直す**。Swift のコンパイルと WebP ツールの取得は既存の `.app` を消す前に行う（失敗しても手元のアプリを壊さないため）
- `lint.sh` — 静的チェックを 1 コマンドにまとめた開発用スクリプト。`bash -n` / shellcheck / shfmt / `osacompile`（AppleScript と JXA）/ `swiftc -typecheck` を実行する。検査のみで、変換・削除・ビルドには関与せず、bundle にも同梱しない。shellcheck / shfmt が未インストールの環境では該当の層を `SKIP` して exit 0 を保つ（必須の開発依存を増やさないため）
- `tests/bundle.sh` — ビルドしたアプリに同梱した WebP ツールのテスト。PATH を同梱先と macOS 標準だけに絞り、依存先・署名・各形式の変換・動く GIF のフレーム数を見る。アプリは起動しない
- `THIRD_PARTY_LICENSES.txt` — 同梱する WebP ツールと、それに静的にリンクされたライブラリのライセンス。bundle にも入れる
- `tests/run.sh` — `convert.sh` 層（1 ファイルの変換）と `run.sh` 層（stdout のサマリ契約・作業ディレクトリの契約・並列度）の自動テスト。素の bash で書き、テストフレームワークは使わない。素材も出力も `mktemp -d` した作業ディレクトリの中だけに作り、**利用者の実ファイルには触れない**。素材は 1 枚の PNG（標準の壁紙、無ければ埋め込みの 8x8 PNG）から `sips` で各形式へ派生させる（アニメーション WebP だけは `webpmux` で作る。`brew install webp` に含まれる）。1 件でも失敗すれば非 0 で終了する。`DROPVERT_TEST_KEEP=1` を付けると作業ディレクトリを残す。ケースは層ごとに 2 つの節に分かれている（`case_run_*` が `run.sh` 層）。余白トリムが要るケースは、矩形を返すだけの `Trim` スタブと `convert.sh` / `run.sh` のコピーを 1 つのディレクトリに揃えて呼ぶ（`make_trim_sandbox`）

## 設定（`defaults`）

設定は `defaults` のドメイン `io.github.suemura.dropvert` に保存します。キーはすべて string 型です。

- `quality` — `"0"`〜`"100"` または `"lossless"`（既定 `"85"`）
- `format` — `"webp"` / `"avif"` / `"jpeg"` / `"png"`（既定 `"webp"`）
- `originalAction` — `"trash"` / `"keep"`（既定 `"trash"`）
- `trimPadding` — `"on"` / `"off"`（既定 `"off"`）。単色余白の自動削除。AppleScript 側でシェルの語彙 `1` / `0` に写して `run.sh` へ渡す

書くのは `Prefs.swift` だけ、読むのは `Dropvert.applescript` の `loadSettings` だけです。読み出しは毎回検証し、未設定・不正値なら既定値に落とします（**書き戻さない**。設定を触っていない利用者の plist を作らないため）。手で `defaults write` された値や古いバージョンが書いた値から身を守る役目もあるので、`Prefs` 側で検証しているからといって省かないでください。

ドメイン名は `Dropvert.applescript` の `property prefsDomain`、`Prefs.swift` の `Pref.domain`、`build.sh` の `bundle_id` の **3 箇所に書いてあり、一致していないと設定が黙って無視されます**。値の語彙（`trash` / `keep` など）も両側で一致させてください。チェックボックスが off のときも `"keep"` を明示的に書きます（キーを消すと読み手が既定の `"trash"` に落ち、チェックを外したのに元ファイルがゴミ箱へ行きます）。

形式ごとの品質の扱い（`sips` の実測に基づく）:

- WebP — 数値は `cwebp -q N`、`lossless` は `cwebp -lossless`（本当に可逆）
- JPEG — 数値は `sips -s formatOptions N`、`lossless` は `best`（可逆圧縮は存在しない）
- AVIF — 数値は `sips -s formatOptions N`。ただし **`100` と `best` は sips が Error 13 で失敗する**ため、`100` と `lossless` はどちらも `99` に丸める
- PNG — もともと可逆なので `formatOptions` を渡さない（渡しても無視される）

stdout の契約は 2 段になっています。`convert.sh` の 1 行契約は `run.sh` が、`run.sh` のサマリ契約は AppleScript 側の分岐が依存しています。変更する場合は依存する側も同時に直してください。

## ビルドと確認

```sh
./build.sh                  # ~/Applications/Dropvert.app を生成
./build.sh /Applications    # 出力先を指定
```

ビルドには `swiftc`（Xcode か Command Line Tools）が必要です。設定ウィンドウをコンパイルするためで、実行時に増える依存はありません。配布用ではなくローカルビルドなので、universal 化はせずネイティブアーキテクチャのみを作ります。

ビルドは既存の `.app` を削除してから作り直します。ソースを編集したら必ず再ビルドしてください。**アプリ内の `convert.sh` を直接編集しても、次のビルドで上書きされます。**

構文チェックのみ行う場合は `./lint.sh` を使います（`bash -n` / shellcheck / shfmt / `osacompile`（AppleScript と JXA）/ `swiftc -typecheck` をまとめて実行。shellcheck / shfmt は `brew install shellcheck shfmt`、無ければ `SKIP`）。個別に実行する場合:

```sh
osacompile -o /dev/null Dropvert.applescript
bash -n convert.sh && bash -n run.sh && bash -n build.sh
```

設定ウィンドウだけを単体でビルドして動かす場合:

```sh
/Library/Developer/CommandLineTools/usr/bin/swiftc \
  -sdk /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk \
  -O -o /tmp/Prefs Prefs.swift && /tmp/Prefs
```

### 同梱している WebP ツール

`build.sh` が libwebp の公式バイナリ（macOS arm64）を取得し、`cwebp` と `gif2webp` を `Contents/Resources/webp/` に置きます。版と SHA-256 は `build.sh` の `webp_version` / `webp_sha256` に固定してあります。取得したものは `.cache/` に残し、使うたびに照合します。対応するのは Apple シリコンだけです。

droplet は、同梱の 2 つを起動できることを確かめてから、その場所を PATH の先頭に足します（`bundledToolDir`）。起動できなければ Homebrew などで入れたものを使います。アプリのパスに `:` が入っている場合（Finder で名前に `/` を含むフォルダの下）も、PATH に書けないため同梱版は使えません。`cwebp` の存在確認も `convert.sh` の変換も同じ PATH を見るので、参照先は必ず揃います。`convert.sh` は同梱版を意識しません（単体で呼ぶと、手元の PATH にあるものを使います）。

版を上げる手順:

1. [配布元](https://storage.googleapis.com/downloads.webmproject.org/releases/webp/index.html)の `libwebp-<版>-mac-arm64.tar.gz` を取得し、`shasum -a 256` の値と版を `build.sh` に書く
2. `otool -L`（`/usr/lib` 以外に依存していないか）と `otool -l` の `minos`（対応する macOS）を確認し、変わっていれば README の必要環境を直す
3. `strings -a cwebp` で静的にリンクされたライブラリと版を調べ、`THIRD_PARTY_LICENSES.txt` を更新する。**GPL の JBIG-KIT などが増えていたら同梱しない**
4. `./build.sh` のあと `./tests/bundle.sh <Dropvert.app>` を実行する

## テスト方法

CI（`.github/workflows/ci.yml`、`macos-latest`）が push / PR ごとに自動で回すのは **`./lint.sh`・`./tests/run.sh`・ビルド + 署名検証・`./tests/bundle.sh`**です。`convert.sh` や `run.sh` を変更したら、手で試す前に `./tests/run.sh` を回してください（49 ケース、10 秒ほど）。

```sh
./tests/run.sh                      # convert.sh 層と run.sh 層の自動テスト
DROPVERT_TEST_KEEP=1 ./tests/run.sh # 失敗を調べるとき（作業ディレクトリを残す）
```

次の層は CI では確認できません。**変更したら手で確かめてください。**
- 実際のドラッグ&ドロップ（`odoc` イベント）と、進捗ウィンドウの「N / 全件 (X%)」の更新
- 進捗ウィンドウの「停止」ボタンと、その連打時の後始末
- `trash.js` を壊したアプリのコピーでの失敗検知
- 設定ウィンドウの見た目（後述の「人が見てください」の項目）

変更したら `convert.sh` を直接呼んで確認してください。ドロップ操作を含む全体の確認は `open -a` で再現できます（実際のドロップと同じ `odoc` イベントが送られます）。

```sh
open -a ~/Applications/Dropvert.app /tmp/t/a.png /tmp/t/b.jpg
```

```sh
# テスト素材の作り方（macOS 標準の壁紙を利用）
sips -s format png /System/Library/CoreServices/DefaultDesktop.heic --out /tmp/t/a.png

./convert.sh /tmp/t/a.png 85          # 第 3 引数を省略すると webp
./convert.sh /tmp/t/a.png 85 avif     # webp / avif / jpeg / png
./convert.sh /tmp/t/a.png 85 webp 1   # 第 4 引数の 1 で単色余白を切り落とす

# 複数ファイルをまとめて（第 3 引数は並列度。0 で hw.ncpu、1 で逐次）
ls /tmp/t/*.png > /tmp/t.list
./run.sh /tmp/t.list 85 0

# 第 4 引数に作業ディレクトリを渡すと進行度を覗ける（別のシェルで results/ を数える）
# 第 5 引数は出力形式、第 6 引数は余白トリム
WD=$(mktemp -d -t dropvert-work)
./run.sh /tmp/t.list 85 0 "$WD" avif 1
```

余白トリムを試すときは `Trim` をローカルにビルドしておいてください。`convert.sh` は自分と
同じディレクトリから探すため、無ければ**黙ってトリムなしで変換します**（「効かない」ではなく
「テストが通ったように見える」状態になります）。

```sh
swiftc -O -o ./Trim Trim.swift    # 落ちる場合は build.sh と同じ Command Line Tools のパスと -sdk を使う
./Trim /tmp/t/pad.png             # "x y w h 元の幅 元の高さ" / NONE / FAIL:理由
```

設定を変えた状態の確認は `defaults` を直接書き換えるのが早い（設定画面を開く必要はない）。ただし**後片付けで `defaults delete <ドメイン>` を実行しないでください**。利用者が設定画面で選んだ値ごと消えます（実際に検証スクリプトでこれをやり、利用者の「余白の自動削除」が無効に戻って「機能が効かない」という報告につながりました）。触ったキーだけを `defaults delete <ドメイン> <キー>` で消すか、事前に読み出して元の値へ戻してください。

```sh
defaults write io.github.suemura.dropvert format -string avif
defaults write io.github.suemura.dropvert originalAction -string keep
defaults write io.github.suemura.dropvert trimPadding -string on
defaults delete io.github.suemura.dropvert     # デフォルトに戻す
```

最低限、次のケースを確認してください。

- PNG / JPEG（大文字拡張子 `.JPG` を含む）
- HEIC など `sips` 中間変換を通る形式
- 出力名の衝突（同名 `.webp` が既にある状態）
- `.webp` を入力 → `SKIP` を返すこと（出力形式が `jpeg` なら `.jpg`、`png` なら `.png` が `SKIP`）
- 出力形式ごとの変換（`avif` / `jpeg` / `png`）と、`lossless` / `100` / `0` の品質指定
- 未知の出力形式（`./convert.sh a.png 85 tiff`）→ `FAIL:未知の出力形式`
- 不正な品質（`abc` / `150`）→ 既定の 85 で変換されること
- 壊れたファイル（`echo bad > x.png`）→ `FAIL:` を返し、出力の残骸が残らないこと
- フォルダ → 削除されないこと
- スペース・日本語・絵文字を含むファイル名

並列化に関わる部分は特に次を確認してください。ここが崩れると失敗したファイルを削除する事故になります。

- 同一ディレクトリで同じ出力名を狙う入力（`a.png` と `a.tiff` など）→ 採番が重複しないこと
- 同じ入力を多重に並列変換（`seq 1 60 | xargs -P 12 -I{} ./convert.sh /tmp/race/a.png 85`）→ 出力パスがすべてユニークで 0 バイトの残骸が残らないこと
- 正常なファイルと壊れたファイルの混在 → 壊れた方だけが残ること
- 200 件を超えるドロップ → ゴミ箱への移動が `xargs` で分割されても全件移動されること
- 並列度 1 と `hw.ncpu` で結果が一致すること

進行度表示に関わる部分は次を確認してください。

- 40 件程度の HEIC をドロップ → 進捗ウィンドウが出て「N / 全件 (X%)」が単調に増え、完了とともに消えること
- 1 件だけのドロップでも破綻しないこと
- 200 件を超えるドロップ → 誤って「ゴミ箱への移動に失敗」が出ないこと
- `trash.js` を壊したアプリのコピー（`Resources/trash.js` を書き換えて再署名）でドロップ → 「ゴミ箱への移動に失敗」が出て、元ファイルが残ること。失敗検知が生きていることの確認
- 進捗ウィンドウの「停止」を押す → 変換済みの分だけ元ファイルがゴミ箱へ移動し、通知が「中止 — N 件変換 / M 件未処理」（1 件以上変換できていれば、後ろに変換できた分の合計サイズ）になること。未着手のファイルは変換もされず削除もされないこと
- 「停止」を連打する（後始末の最中にもう一度押す）→ ゴミ箱への移動・作業ディレクトリの削除・通知がすべて実行されること

余白トリムに関わる部分は次を確認してください。**元の絵を削る操作なので、削りすぎないことを優先します。**

- 単色余白（白 / 白以外）の PNG → 余白がちょうど削れること
- 片側だけの余白（上だけ、左右だけ）→ その辺だけ削れること
- 余白の中に 1px でも異なる色がある → その手前で止まること
- 余白なし / 全面が単色 → 何も削られないこと（全面単色は特に、走査が領域を使い切る境界条件）
- 4 形式すべて（`cwebp -crop` の経路と `sips --cropOffset` の経路の両方）で同じ矩形になること
- 透明な余白 → 削れること。中身に残った半透明が保たれること
- HEIC → 絵が回転・ずれしていないこと（中間変換の座標系の確認）
- GIF → 削られず、アニメーションが保たれること
- `Resources/Trim` を消したアプリ → トリムなしで変換が成功し、エラーにならないこと

同じ形式のまま余白だけ削る経路（`.webp` を WebP 設定でドロップするなど）は特に次を確認してください。**リネームが絡むため、元ファイルを踏み潰す事故につながりえます。**

- 余白のある `.webp` をドロップ → **元と同じ名前**で置き換わり、元ファイルがゴミ箱にあること
- 余白のない `.webp` → `SKIP`。ファイルが増減せず、中身も変わらないこと
- トリムが無効なとき → 従来どおり `SKIP`
- 元ファイルを残す設定 → リネームせず `-1` が付いたまま残り、元ファイルも残ること
- **`trash.js` を壊したアプリのコピーでドロップ → 元ファイルが無傷で残り、出力は `-1` のまま**（ゴミ箱への移動が失敗したのにリネームが走ると元ファイルを踏み潰す。ここが最後の砦）
- **アニメーション WebP → `SKIP` され、フレーム数が変わらないこと**。**ICC プロファイルを付けたもの**（`webpmux -set icc <profile> in.webp -o out.webp`）でも同じであること
- 同じディレクトリに `x.webp`（同形式）と `x.tiff`（別形式）→ 採番が重複せず、リネームの宛先も重複しないこと

同梱の WebP ツールの選択に関わる部分は次を確認してください（`tests/bundle.sh` は `convert.sh` を直接呼ぶので、droplet の切り替えは通りません）。アプリのコピーを書き換えたら再署名してください。

- `Resources/webp/` を消したコピー、`gif2webp` だけを壊したコピー → どちらも Homebrew のものに切り替わり、PNG と GIF を変換できること
- `basePath` から Homebrew の場所を外したコピー → 同梱版だけで変換できること。さらに `Resources/webp/` も消すと、案内のアラートが出て元ファイルが残ること

設定に関わる部分は次を確認してください。設定は GUI を開かなくても `defaults` を直接書けば試せます。

- 設定を一度も触っていない状態（`defaults delete` 後）でドロップ → WebP / 品質 85 / ゴミ箱へ移動になること
- `format` を `avif` にしてドロップ → `.avif` が生成されること
- `originalAction` を `keep` にしてドロップ → 変換後も元ファイルが残ること
- `trimPadding` を `on` にしてドロップ → 単色余白が切り落とされること。未設定なら切り落とされないこと
- 不正な値（`format=bogus` / `quality=999` / `originalAction=nonsense` / `trimPadding=yes`）を書いてドロップ → 既定値で動くこと
- 設定ウィンドウを起動しただけ（何も操作せず閉じる）→ plist が作られないこと、保存済みの値が書き換わらないこと
- 4 キーが `defaults read-type` で `string` を返すこと
- **設定ウィンドウを開いたままドロップ** → 待たされずに変換が始まり、ウィンドウも生き残ること
- ダブルクリックを繰り返す → `Prefs` のプロセスが 1 つのままで、ウィンドウが二重に開かないこと
- `Contents/Resources/Prefs` を消したアプリのコピー（再署名する）を開く → 「設定画面を開けません」のアラートが出ること

設定ウィンドウの見た目は自動で確認できません。次は人が見てください。

- ウィンドウが前面に出る／タイトルバー右上の出力形式ポップアップが見えている
- スライダーのドラッグ中にキャプションが追随し、離した時点で保存される
- PNG に切り替えるとスライダーが無効になり、WebP に戻すと元の値で復帰する
- 「デフォルトに戻す」で 4 項目とも既定値の表示に戻る（余白削除のチェックは外れる）
- 余白削除のチェックボックスと説明文が、元ファイルのチェックボックスと重ならずに並んでいる
- ⌘W / ⌘Q でウィンドウが閉じる

## 注意点

- **macOS の `sips` は WebP を書き出せません**（読み込みのみ）。`sips --formats` で `org.webmproject.webp` に `Writable` が付いていないことが確認できます。書き出しは同梱の `cwebp` が担当します（起動できない環境では Homebrew のもの）。逆に AVIF / JPEG / PNG は `Writable` なので、`sips` だけで書き出せます（外部依存を増やさないため `avifenc` は使いません）
- **`sips` の AVIF 書き出しは `formatOptions 100` と `best` で失敗します**（`Error 13: an unknown error occurred`。99 までは成功する）。品質 100 と `lossless` は 99 に丸めています。`formatOptions lossless` は受け付けられますが、実測では 99 指定よりずっと小さいファイルになり可逆ではないため使っていません
- **`sips -g` は読めないファイルにも終了コード 0 を返します**。寸法が `<nil>` になるだけなので、`convert.sh` は表示された値で出力が読めるかを判断しています。途中で切れた WebP は検出できますが、**JPEG / PNG / AVIF は先頭さえ読めれば正しい寸法が出ます**（半分に切れたファイルをデコードしても成功扱いになります）。この 3 形式は、エンコーダの終了コードと一時ファイル経由の `mv` が頼りなので、どちらも外さないでください
- **`sips` の出力を予約済みの出力ファイルへ直接書かせないでください**。途中で失敗すると壊れた非 0 バイトのファイルが残り、呼び出し側が「変換成功」と誤認して元ファイルを削除します。一時ディレクトリへ書き、サイズを確認してから `mv` しています
- **`set -u` の下で空配列を展開しないでください**。macOS の `/bin/bash` は 3.2 で、`arr=()` に対する `"${arr[@]}"` が `unbound variable` になります。`convert.sh` の `sips` オプション配列は必ず 1 要素以上を持たせ、`build.sh` の `swiftc_sdk` は空になりうるので `${arr[@]+"${arr[@]}"}` で展開しています。**`bash -n` では検出できません**（実行して初めて落ちます）。しかもこの環境では `swiftc` が Xcode のライセンス未同意で落ちてフォールバック側（配列に要素がある）を通るため、ライセンス同意済みの環境でしか露見しません。`swiftc` のスタブを PATH の先頭に置いて確かめられます
- **ビルド後に bundle の中身を書き換えたら必ず再署名してください**。`osacompile` はアプリに ad-hoc 署名を付けます。その後 `Info.plist` や `Resources/` を変更すると署名が壊れ、`codesign --verify` が `invalid Info.plist (plist or signature have been modified)` を返す状態になります。この状態のアプリは macOS から不正扱いされ、**TCC の権限ダイアログが表示されないまま権限が拒否されます**（AppleEvents ならエラー -1743）。`build.sh` は最後に `codesign --force --sign -` を実行して検証まで行います
- **`sips` は範囲外の `--cropOffset` をエラーにせず黙ってクランプします**。矩形が壊れていても「変換成功」になり、**別の絵になった出力で元ファイルがゴミ箱へ行きます**。`Trim` に元画像の寸法まで返させ、`convert.sh` が範囲内に収まることを確かめてから渡しているのはこのためです。検証を外さないでください
- **`sips` の `--cropOffset` は「Y X」の順で、左上を原点として扱います**。`sips --help` の `offsetY offsetH` という表記は当てになりません（実測で確認）。`cwebp -crop <x> <y> <w> <h>` も左上原点で、両者の座標系は一致します。EXIF の Orientation は `CGImageSource` / `cwebp` / `sips` のいずれも適用しないため、生ピクセル座標で測った矩形をそのまま渡せます
- **HEIC などが通る `sips` の中間変換経路では、切り出しを `cwebp` ではなく前段の `sips` に付けてください**。矩形は元ファイルを測って得たものなので、それを読むツールに渡すのが確実です
- **`CGContext` は `CGImageAlphaInfo.last`（non-premultiplied）を受け付けません**。エラーを出さずに `nil` を返すだけなので気づきにくいです。`premultipliedLast` を使ってください
- **ゴミ箱への移動に Finder を使ってはいけません**。`tell application "Finder" to delete` は AppleEvents（自動化）の権限を要求します。ad-hoc 署名のアプリは再ビルドごとに同一性が変わるため権限が定着せず、上記の署名問題とも重なって「ダイアログも出ないのに失敗する」状態になりました。`NSFileManager` の `trashItemAtURL`（`trash.js`）は権限を一切必要とせず、ゴミ箱の「元に戻す」も機能します
- **Homebrew の `cwebp` を同梱しないでください**。libpng などの dylib に `/opt/homebrew` の絶対パスで依存しているうえ、`minos` がビルドした macOS と同じ版になるため、他の Mac では起動しません
- **droplet の PATH は最小構成です**。Homebrew のパスは通っていないため、`do shell script` の前に PATH を明示的に設定しています（`shellPrefix`）。新しい外部コマンドを使う場合は注意してください
- **並列実行の前提を壊さないでください**。`run.sh` は入力に連番を振り、`inputs/NNN` と `results/NNN` の 1:1 対応で結果を受け取ります。複数プロセスの stdout を 1 つのパイプに集約すると行が混ざり、入力と結果の対応が崩れて**失敗したファイルを削除する**事故になります。集約は逐次で行ってください
- **`run.sh` の集約ループと `convert.sh` で、文字列の加工に外部コマンドを使わないでください**。1 件ごとに `cat` / `head` / `basename` / `tr` を起動すると、小さい画像では集約だけで全体の半分の時間を占めます（200 件で約 1 秒）。`printf -v`・`read`・パラメータ展開で済ませています
- **`read` で値を受け取る変数は、毎回空にしてから読んでください**。ファイルを開けないと `read` は実行されず、**1 つ前のファイルの値が残ります**。集約ループでこれが起きると、失敗したファイルが前の成功結果を引き継いで `LIST` に載り、ゴミ箱へ行きます。また末尾に改行が無いファイルでは値を読めても終了コードが 1 になるので、成否は終了コードではなく変数の中身で判断します
- **`basename` を `${path##*/}` に置き換えるときは末尾の `/` を先に落としてください**。フォルダは AppleScript から末尾 `/` 付きで渡ってくるため、そのままだと名前が空になります
- **出力名の採番は `noclobber` による予約です**。`while [ -e "$out" ]` に戻すと、並列実行時に複数プロセスが同じ名前を掴みます。予約に使った 0 バイトファイルは `convert.sh` の EXIT trap が回収するため、trap の設定は必ず予約より前に置いてください
- **ファイル名に改行を含むファイルは変換しません**。入力リストは改行区切りなので行がずれ、別のファイルを削除しうるためです。AppleScript 側で検出して失敗として扱っています
- `do shell script` に渡す引数は必ず `quoted form of` を通してください。スペースを含むファイル名が壊れます
- **パスをコマンドラインに積み上げないでください**。入力リストは一時ファイル経由、ゴミ箱へ渡すパスは NUL 区切りリストから `xargs -0 -n 200` で渡しています。数百件のドロップでコマンドライン長の上限にかかるのを避けるためです
- **`do shell script` は同期呼び出しです**。待っている間 AppleScript は 1 行も進めないため、進行度を出すには `run.sh` をバックグラウンドで起動し（`... & echo $!` で PID を受け取る）、`results/` を数えるポーリングを自分で回す必要があります。素直に `progress completed steps` を書いても「0 のまま固まって最後に消える」だけです。副産物として `do shell script` の暗黙のタイムアウト（2 分）にもかからなくなっています
- **進捗ウィンドウは途中で閉じられません**。`progress total steps` を 0 に戻しても残り、`on open` を抜けたときに初めて消えます。そのため失敗アラートを出す経路では、アラートを閉じるまで満杯の進捗バーが背後に残ります（許容している挙動です）
- **進捗ウィンドウの「停止」ボタンは AppleScript にエラー -128 を投げます**。捕まえずに放置すると後始末（ゴミ箱への移動・作業ディレクトリの削除）が飛びます。`cancel` フラグを置いて `run.sh` を自然に終わらせ、通常のサマリ経路で後始末する形にしてあります
- **「停止」は後始末の最中もずっと押せます**。進捗ウィンドウは `on open` を抜けるまで閉じられないため、変換後の処理中に 2 回目を押されても飛ばないよう、ゴミ箱への移動と後片付けを先に済ませて画面表示を最後に回し、表示部分は -128 を握り潰しています。ポーリングの `try` も `-128` 限定にせず、見張り自体が失敗した場合も中止扱いで同じ後始末経路に流します
- **ゴミ箱へ移動するコマンドにパイプを足さないでください**。`do shell script` はパイプ全体（末尾のコマンド）の終了ステータスしか見ないため、`osascript` が起動できなかった場合の失敗を取りこぼします。ビルド後に `Resources/` を書き換えて再署名を忘れた状態がまさにこれに当たり、**元ファイルが 1 件もゴミ箱へ行っていないのに「N 件変換」と通知して静かに終わる**ことになります
- **`run.sh` の生存確認に `kill -0` を使わないでください**。`exit` を書けなかった場合、PID が別プロセスに再利用されると永久に「実行中」を返してポーリングが終わりません。`ps -o command=` でコマンド行まで確認しています。中止待ちのループにも時間の上限を置いています
- **設定ウィンドウは同期で待ってはいけません**。`do shell script` で `Prefs` の終了を待つと、アプレットは一度に 1 つのイベントしか扱えないため、**設定ウィンドウを開いている間にドロップされたファイルが処理されません**（ウィンドウを閉じるまで `on open` が始まらない）。バックグラウンドで起動して即座に制御を返し、二重に開かないための制御は `Prefs` 側（`flock` によるロックと distributed notification）に持たせています
- **バックグラウンド起動は失敗を返しません**。シェルは即座に 0 を返すため、バイナリが壊れていても「ダブルクリックしても無反応」で終わります。**失敗したときだけ**終了コードを一時ファイルに書かせ（`... || echo $? >file`）、0.7 秒待って中身が空かどうかを見ています。成功時に書かせる形にすると、待ち時間の後にファイルを消しても、設定ウィンドウを閉じたときにリダイレクトが同じパスを作り直してゴミが残ります。この方式のため、設定ウィンドウを開いている間は終了コードを待つ `sh` プロセスが 1 つ並走します（CPU は使いません）。`pgrep -f` はこの `sh` のコマンド行にもマッチするので、プロセス数を数えるときは `pgrep -x Prefs` を使ってください
- **`DispatchWorkItem` は `cancel()` したあと `perform()` しても本体が実行されません**。設定の遅延書き込みを「work item に持たせて flush で perform」する形にすると、**スライダーを動かして 0.2 秒以内にウィンドウを閉じた値が黙って消えます**。書き込む値そのものを保持してください
- **`NSApp.terminate` ではウィンドウの `windowWillClose` が呼ばれません**。⌘W / ⌘Q を自前で拾って terminate する構成では、`applicationWillTerminate` でも遅延中の書き込みを flush する必要があります
- **`NSTitlebarAccessoryViewController` の view は frame でサイズを与えてください**。素の `NSView` は intrinsic size を持たないため、Auto Layout の制約だけで組むと幅 0 に潰れ、**何も表示されないのにエラーも出ません**
- **`Contents/Resources/` に置いた実行バイナリは通常のリソースとして封印されます**（`CodeResources` に `hash` / `hash2` だけが載り、`cdhash` を持つ nested code にはならない）。そのため `codesign --verify --deep --strict` は通ります。ただし bundle の署名より**前に**バイナリを個別に ad-hoc 署名してください。署名後に中身を差し替えると bundle の署名が壊れます（上の落とし穴と同じ）
- **Xcode のライセンスに同意していない環境では `/usr/bin/swiftc` も `xcrun` も落ちます**（`You have not agreed to the Xcode license agreements`）。Command Line Tools の `swiftc` は使えますが、`xcrun` 経由で SDK を解決できないため `-sdk /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk` を明示する必要があります。`build.sh` はこの順で自動的にフォールバックします
- **設定ウィンドウの `NSApplication.activationPolicy` は `.accessory` です**。`.regular` にすると Dock に Dropvert とは別のアイコンがもう 1 つ出ます。代わりにメニューバーを持たないため、⌘W / ⌘Q は `NSEvent.addLocalMonitorForEvents` で自前で拾っています
- **`CFBundleIdentifier` を変えると通知の許可や LaunchServices の登録がリセットされます**。設定の保存先ドメインでもあるため、変更すると保存済みの設定も読めなくなります（`build.sh` の `bundle_id` と `Dropvert.applescript` の `prefsDomain` は必ず一致させること）
- **AppleScript の文字列比較は大文字小文字を区別しません**。`"LOSSLESS" is "lossless"` は true になります。`defaults` に保存する値は、比較で一致した側の定数を代入して正規化しています（シェル側は大文字小文字を区別するため）
- **出力を元の名前へ戻すリネームは、必ずゴミ箱への移動の後に置いてください**。宛先（＝元ファイルのパス）が空くのは移動が成功したあとだけです。移動に失敗していれば元ファイルがそこに残っているため、宛先の存在確認（と `mv -n`）がそのまま踏み潰しの歯止めになります。順序を入れ替えると**元ファイルを上書きして失う**経路になります
- **アニメーション WebP を `sips` に通すと 1 フレームに潰れます**。同じ形式へ書き戻す経路（`sips` で PNG 中間 → `cwebp`）でこれをやると、アニメーションが失われた出力で元ファイルがゴミ箱へ行きます。`convert.sh` は同形式パスに限りヘッダを見て `SKIP` します
- **アニメーション WebP の判定に `ANIM` チャンクを探してはいけません**。手前に ICC プロファイル（`ICCP`）が入っていると位置が後ろへずれます（実測: ICC 無しなら 30 バイト目、`sRGB Profile.icc` を付けると 3182 バイト目）。先頭だけを読む実装だとアニメーションを静止画と読み違え、**1 フレームに潰れた出力で元ファイルが削除されます**。`VP8X`（12 バイト目）の存在と、20 バイト目のフラグの `0x02` を見てください。この位置は固定です
- **失敗アラートが出ている間、次のドロップは処理されません**。アプレットは一度に 1 つのイベントしか扱えないため、アラートを閉じるまでアプリが生き続け、その間の `open -a` は取りこぼされます。連続してドロップする自動テストを組むときは、壊れたファイルを混ぜないか、1 回ごとにアプリの終了を待ってください（ゴミ箱への移動はアラートより前に済んでいるので、元ファイルの扱いは正しく行われます）
- **AppleScript の数値は大きくなると表示や計算が崩れます**。実数は 10000 以上で `1.0E+4` のような指数表記になり、`round` は 2^31 を超えると桁あふれして負の数を返します（エラーは出ません）。バイト数や増加率を扱う `sizeText` 周りは、割って小さくしてから丸めています
- `display notification` は失敗しても例外を投げないことがあります。処理の成否をこれで判断しないでください
- **macOS のツールが書き出す TIFF はタイル形式で、`cwebp` が読めません**（`TIFF tile dimension (512 x 512) is too large.`）。`sips` や Preview で作った TIFF がこれに当たります。`convert.sh` は TIFF を `sips` で PNG に中間変換してから `cwebp` に渡す経路に回しています。`cwebp` へ直接渡す形に戻さないでください（タイルでもストリップでも読めるのは `sips` を通す経路だけです）
- **`NSFileManager` の `trashItemAtURL` は GUI セッションがなくても動きます**。GitHub Actions の `macos-latest`（SSH セッションすら無い状態）で実測したところ、ファイルは `~/.Trash` へ移動し、`trash.js` は成功どおり 0 バイトを返しました。ゴミ箱への移動を CI のテストに含めても構いません（Finder への AppleEvent だったら権限が無くて動きません）
- **`lint.sh` は shellcheck / shfmt が無いと `SKIP` して exit 0 を返します**。CI でそのまま使うと「入っていないから緑」になるため、ワークフロー側で `command -v` による存在確認と、ログに `SKIP` が出たら失敗させる歯止めを置いています。`lint.sh` 側に strict モードを足していないのは、ローカルでは brew を必須にしたくないためです
- **シェルのコメントの最初の単語を `shellcheck` にしないでください**。shellcheck はコメント先頭の `shellcheck` を directive として解釈しようとし、続きが `key=value` の形でないと SC1073 / SC1072 のエラーになります（日本語の説明文でも同様）。また directive 行に `--` などで理由を続けて書くのも同じエラーになります。disable の理由は directive の**前の行**に、`shellcheck` という単語を行頭以外に置いて書いてください（`lint.sh` と `run.sh` で実際に 2 回踏んだ罠です）

## 開発ハーネス（`.claude/`）

- **コマンド**: `/start-issue <Issue番号>`（Issue 起点で worktree 作成 → 計画 → 実装 → 検証 → レビュー → PR 作成まで自走）、`/review-pr <PR番号>`、`/resolve-pr-comments <PR番号>`
- **エージェント**: `planner`（実装計画と Sprint Contract の策定）、`reviewer`（PR 作成前の独立レビュー）
- **ルール**: `workflow-orchestration` — サブエージェントの使い分け、コンテキストの手渡し、完了前検証の指針

@.claude/rules/workflow-orchestration.md

## コミット・公開について

- コミットメッセージは通常の記述で構いません（Conventional Commits 推奨）
- README.md / CLAUDE.md などのドキュメントは通常の日本語で記述します
- 公開リポジトリのため、絶対パス（`/Users/...`）や個人情報をコミットしないでください
