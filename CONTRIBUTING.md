# 開発者向けの説明

使い方は [README.md](README.md) を見てください。ここでは、ソースからのビルド、内部の仕組み、テスト、リリースの手順を説明します。設計上の原則は [CLAUDE.md](CLAUDE.md) に、macOS 固有の落とし穴は触るファイルごとに [.claude/rules/](.claude/rules/) にまとめています（どれを読むかは CLAUDE.md「注意点」の表にあります）。コードを変える前に、一度目を通してください。

不具合の報告や要望は [Issue](https://github.com/Suemura/dropvert/issues) へ、修正は Pull Request で送ってください。機能の追加は、作り始める前に Issue で相談してください。設定や操作を増やさないことを優先しているため、見送る場合があります。

## ビルド

```sh
./build.sh                  # ~/Applications/Dropvert.app を生成
./build.sh /Applications    # 出力先を指定
```

`swiftc`（Xcode か Command Line Tools）が必要です。設定ウィンドウなどの小さなバイナリをコンパイルするためだけに使うので、実行時の依存は増えません。

初回のビルドでは WebP ツール（[libwebp](https://developers.google.com/speed/webp/download) の `cwebp` / `gif2webp`、約 5 MB）を Google の配布元からダウンロードし、SHA-256 を照合してから同梱します。2 回目からは `.cache/` に保存したものを使います。

既存の `Dropvert.app` は作り直されます。ソースを編集したら、必ず再ビルドしてください。

### ビルド時の設定

同時に変換する数だけは設定画面に置いていません。変更する場合は `Dropvert.applescript` の先頭を編集し、`./build.sh` を再実行してください。

```applescript
property parallelism : "0"
```

`parallelism`（同時に変換する数）:

- `"0"` — CPU コア数を使う（デフォルト）
- `"1"` — 逐次実行
- `"2"` 以上 — 指定した数だけ同時に変換

## 構成

```
dropvert/
├── Dropvert.applescript  # droplet 本体。ドロップ受付、進捗表示、結果通知
├── Prefs.swift           # 設定ウィンドウ（ダブルクリックで開く）
├── Trim.swift            # 単色余白・画像の向き・途中で切れていないかを調べる
├── run.sh                # 複数ファイルを並列変換し、結果を集約する
├── convert.sh            # 1 ファイルを変換するロジック
├── trash.js              # ゴミ箱へ移動する JXA スクリプト
├── build.sh              # アプリをビルドし、ad-hoc 署名を付け直す
├── lint.sh               # 静的チェック（開発用。アプリには同梱されない）
├── VERSION               # バージョン番号（build.sh が Info.plist に書き込む）
├── packaging/
│   └── Casks/
│       └── dropvert.rb   # Homebrew cask の雛形（未公開。「リリース」を参照）
├── tests/                # 自動テスト（開発用。アプリには同梱されない）
├── docs/
│   └── manual-testing.md # 手で確かめる項目の一覧
├── .claude/rules/        # ファイルごとの仕様と、macOS 固有の落とし穴
├── THIRD_PARTY_LICENSES.txt  # 同梱する WebP ツールのライセンス
├── .editorconfig
├── README.md             # 利用者向けの説明（日本語）
├── README.en.md          # 利用者向けの説明（英語）
├── CONTRIBUTING.md       # このファイル
├── SECURITY.md           # セキュリティの問題の報告方法
├── CLAUDE.md             # 設計上の原則と、スクリプト間の契約
└── LICENSE
```

`run.sh` / `convert.sh` / `trash.js` と、`Prefs.swift` / `Trim.swift` をコンパイルしたバイナリ、WebP ツールは、Dropvert.app 内の `Contents/Resources/` に同梱され、droplet から呼び出されます。

## スクリプトを単体で使う

`convert.sh` と `run.sh` は単体でも実行できます。ただし、コンパイルした `Trim` が同じフォルダに無いと、余白の削除、画像の向きの補正、途中で切れた画像の検査、画像を複数含むかの検査、透過の検査は行われません。

```sh
./convert.sh path/to/image.png 85          # 第 3 引数を省略すると WebP
./convert.sh path/to/image.png 85 avif     # webp / avif / jpeg / png
./convert.sh path/to/image.png 85 webp 1   # 第 4 引数の 1 で余白を削る
./convert.sh path/to/image.png 85 webp 0 1 # 第 5 引数の 1 で、元より大きくなる出力を捨てる
```

標準出力は次のいずれかです（元ファイルの削除は行いません）。

- 生成されたファイルのパス（成功）
- `KEEP:生成されたファイルのパス`（成功。1 枚だけの画像になった、または透過が失われたので、元ファイルは残すべきもの）
- `LARGER`（元より大きくなるので、出力を捨てた。第 5 引数が `1` のときだけ）
- `SKIP`（対象外）
- `FAIL:理由`（失敗。変換ツールが出した元のメッセージは標準エラー出力に出ます）

複数ファイルをまとめて変換する場合は `run.sh` を使います。第 1 引数は 1 行 1 パスのファイルリスト、第 3 引数は並列度、第 5 引数は出力形式、第 6 引数は余白の削除、第 7 引数は元より大きくなる出力を捨てるかどうかです。

```sh
ls ~/Pictures/*.png > /tmp/list.txt
./run.sh /tmp/list.txt 85 0
./run.sh /tmp/list.txt 85 0 "$(mktemp -d)" avif 1 1
```

標準出力はタブ区切りのサマリのみで、変換した件数・スキップ件数・元より大きくなるため変換しなかった件数・失敗の一覧・変換前後の合計サイズ・変換ツールのエラー出力をまとめたファイルのパスと、ゴミ箱へ移してよい元ファイルのパスを並べたリストのパスを返します。元ファイルの削除はここでも行いません（元の名前へ戻すリネームも、ゴミ箱への移動を担当する droplet 側の仕事です）。

## 変換の仕組み

出力形式が **WebP** のとき:

| 入力 | 変換経路 |
| --- | --- |
| PNG / JPEG | `cwebp` で直接変換。PNG は可逆でも試し、小さいほうを使う（十分に縮んだ画像では試さない） |
| GIF | `gif2webp` で変換（アニメーションを保持） |
| TIFF / HEIC / AVIF / BMP / PSD / JPEG XL など | `sips` で PNG に中間変換してから `cwebp` |
| WebP | スキップ（余白を削るときだけ、`sips` で PNG に中間変換してから `cwebp`） |

出力形式が **AVIF / JPEG / PNG** のとき:

| 入力 | 変換経路 |
| --- | --- |
| `sips` が読める形式すべて（PNG / JPEG / TIFF / GIF / HEIC / WebP / BMP / PSD など） | `sips` で直接変換 |
| 出力形式と同じ形式 | スキップ（余白を削るときだけ `sips` で変換） |

- **向き** — WebP / AVIF では、向きの情報（EXIF Orientation）に従って画素を回してから変換します。JPEG / PNG では、向きの情報をそのまま引き継ぎます
- **メタデータ** — `cwebp` には `-metadata icc` だけを渡すので、ICC プロファイル以外は消えます。`sips` は EXIF や GPS を引き継ぎます
- **削除の判定** — 変換コマンドが正常に終了し、出力ファイルがサイズ 0 でなく対象の形式として読めることを確認してから、元ファイルをゴミ箱へ移動します。移動には Finder ではなく `NSFileManager` を使うので、自動化の許可は要りません
- **並列変換** — CPU コア数（`sysctl -n hw.ncpu`）だけ同時に変換します。同時に走るプロセスが同じ出力名を掴まないよう、出力ファイルは `noclobber` で予約してから書き込みます
- **ファイル名に改行を含むファイル** — 内部で使うファイルリストが行単位のため、変換せずに理由を報告します
- **設定** — `defaults`（`~/Library/Preferences/io.github.suemura.dropvert.plist`）に保存します

## チェックとテスト

コードを変更する場合は、静的チェックを 1 コマンドで実行できます。

```sh
./lint.sh
```

シェルスクリプトの構文チェック（`bash -n`）、AppleScript / JXA（`osacompile`）、Swift（`swiftc -typecheck`）は追加インストールなしで動きます。shellcheck と shfmt によるチェックも行うには、次をインストールしてください（未インストールの場合、その項目は `SKIP` と表示されます）。

```sh
brew install shellcheck shfmt
```

変換のテストも 1 コマンドで実行できます。テスト素材と出力は一時ディレクトリの中だけに作られ、手元のファイルには触れません。

```sh
./tests/run.sh
```

実行には `webp`（`cwebp` / `gif2webp` / `webpmux`）が必要です。アプリに同梱しているものとは別に、`brew install webp` でインストールしてください。

ビルドしたアプリに同梱されたツールは、次のコマンドで確認できます（Homebrew の入っていない Mac を再現して変換します）。

```sh
./tests/bundle.sh ~/Applications/Dropvert.app
```

push と Pull Request では GitHub Actions（macOS 15 と最新版）が同じチェックとテスト、ビルド・署名検証を自動で実行します。ドラッグ&ドロップの操作そのものは自動化されていないため、手元での確認が必要です。確認する項目は [docs/manual-testing.md](docs/manual-testing.md) にあります。

## 同梱している WebP ツールの更新

新しい正式版が出ると、`.github/workflows/libwebp.yml` が週に 1 回の確認で Issue を作ります。版の更新は自動では行いません。

版を上げる手順:

1. [配布元](https://storage.googleapis.com/downloads.webmproject.org/releases/webp/index.html)の `libwebp-<版>-mac-arm64.tar.gz` を取得し、`shasum -a 256` の値と版を `build.sh` に書く
2. `otool -L`（`/usr/lib` 以外に依存していないか）と `otool -l` の `minos`（対応する macOS）を確認し、変わっていれば README.md と README.en.md の必要環境を直す
3. `strings -a cwebp` で静的にリンクされたライブラリと版を調べ、`THIRD_PARTY_LICENSES.txt` を更新する。**GPL の JBIG-KIT などが増えていたら同梱しない**
4. `./build.sh` のあと `./tests/bundle.sh <Dropvert.app>` を実行する

## リリース

バージョン番号はリポジトリ直下の `VERSION` に置いています。この 1 ファイルが唯一の出どころで、`build.sh` がビルド時に `Info.plist` の `CFBundleShortVersionString` と `CFBundleVersion` へ書き込みます。Homebrew cask の雛形（`packaging/Casks/dropvert.rb`）も同じ値を持つため、`./lint.sh` が両者の一致を検査します（ズレていれば CI が落ちます）。

```sh
# 1. バージョンを上げる（SemVer）ブランチを切る
git switch -c chore/v0.2.0
echo 0.2.0 > VERSION
# 2. cask 雛形の version も同じ値にする
# 3. 一致とビルドを確認する
./lint.sh && ./tests/run.sh && ./build.sh
# 4. コミットして、cask を最新の Homebrew で確認する（コミット済みの内容を使う）
git commit -am "chore: v0.2.0"
brew update && ./tests/cask.sh
# 5. PR を作ってマージする
git push -u origin chore/v0.2.0
gh pr create --base main --title "chore: v0.2.0" --body "バージョンを 0.2.0 に上げる"

# 6. マージ後、main でタグを打つ
git switch main && git pull
git tag v0.2.0 && git push origin v0.2.0
```

タグを push すると、GitHub Actions（`.github/workflows/release.yml`）が次の順に進め、すべて成功したときだけ GitHub リリースを公開します。

1. タグ名が `VERSION` と一致し、タグのコミットが `main` に入っていることを確かめる
2. macOS 15 と最新版で、CI と同じチェック・テスト・ビルドを行う
3. 変更点の一覧と、`sha256` を埋めた `dropvert.rb`（Homebrew cask）を付けてリリースを公開する

途中で失敗したときは、リリースは公開されません。

- 通信エラーなど一時的な失敗なら、Actions の画面で「Re-run failed jobs」を選びます。添付の途中で落ちた場合は下書きが残ることがあるので、先に Releases の画面で消してください
- コードの修正が要るなら、修正を `main` にマージしてから、タグを消して打ち直します（`git push --delete origin v0.2.0 && git tag -d v0.2.0`）
- 公開したあとはタグを動かさず、版を上げて出し直します。cask の `sha256` が合わなくなるためです

ビルド済みの `.app` は配布していません。Apple Developer Program の証明書による署名と公証（notarization）を持たないため、ダウンロードした `.app` は Gatekeeper に阻まれてしまいます（ad-hoc 署名は公証の代わりになりません）。代わりに、利用者の手元でソースからビルドする Homebrew cask を用意する方針です。

`packaging/Casks/dropvert.rb` は**まだどの tap にも公開していない雛形**です。公開するときは、別リポジトリ `Suemura/homebrew-tap` の `Casks/` に、リリースに添付された `dropvert.rb` を置いてください（雛形そのものは `sha256` が空いたままです）。公開後は次のコマンドで入る想定です。

```sh
brew install --cask suemura/tap/dropvert
```

対象は Apple シリコンと macOS 15 以降です。WebP ツールはアプリに同梱されるため、`webp` formula には依存しません。`git clone` して `~/Applications` に入れたものがある場合は、アプリが 2 つ並ぶので古い方を削除してください。

雛形を実際にインストールできるかは、次のコマンドで確認できます（コミット済みの内容を使い、一時ディレクトリへ入れてから消します。CI でも実行します）。

```sh
./tests/cask.sh
```
