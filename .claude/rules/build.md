---
paths:
  - "build.sh"
  - "lint.sh"
  - "VERSION"
  - "assets/**"
  - "packaging/**"
  - ".github/workflows/**"
  - "tests/bundle.sh"
  - "tests/cask.sh"
  - "tests/zip.sh"
  - "tests/icon.swift"
  - "THIRD_PARTY_LICENSES.txt"
---

# ビルド・署名・配布・CI

ビルドの手順とリリースの手順は CONTRIBUTING.md にあります。ここには、各ファイルの仕様と、実測で分かった落とし穴をまとめています。

## 仕様

- `build.sh` — `Prefs.swift` と `Trim.swift` を `swiftc` でコンパイルし、`osacompile` でアプリを生成し、`run.sh` / `convert.sh` / `trash.js` / `Prefs` / `Trim` と WebP ツール（下記「同梱している WebP ツール」）を `Contents/Resources/` にコピーし、`Info.plist` に `CFBundleIdentifier`（設定の保存先ドメイン）・`CFBundleDocumentTypes`（`public.image`）・バージョン（`CFBundleShortVersionString` と `CFBundleVersion`。値は `VERSION` から読む）を設定し、`assets/Dropvert.icns` を同梱して `CFBundleIconFile` に指定し、`osacompile` が入れた既定のアイコン（`Assets.car` と `CFBundleIconName`）を消し、**最後に ad-hoc 署名を付け直す**。Swift のコンパイルと WebP ツールの取得は既存の `.app` を消す前に行う（失敗しても手元のアプリを壊さないため）
- `assets/` — Dropvert のアイコン。透明背景付き 1024×1024 PNG が元画像兼 README 用で、ICNS はビルド時にそのまま同梱する。中身は 128〜1024px の 6 種類（`ic07` `ic08` `ic09` `ic10` `ic13` `ic14`）だけで、小さい表示は macOS が縮小する（下記「注意点」参照）。アイコンを変更するときは両方を更新する。実行時・ビルド時の追加ツールは不要
- `VERSION` — バージョン番号（SemVer）を 1 行だけ書いたファイル。**バージョンの唯一の出どころ**で、読んで書き込むのは `build.sh` だけ（`Info.plist` の `CFBundleShortVersionString` と `CFBundleVersion` に同じ値を入れる）。SemVer かどうかは `build.sh` と `lint.sh` の両方が検査する（前者は plist に不正な値を書かないため、後者はビルドせずに気づけるようにするため）。`git describe` を使わないのは、cask がソースの tarball を展開してビルドする経路に `.git` が無いため。読み込みと検証は既存の `.app` を消す**前**に置く
- `packaging/Casks/dropvert.rb` — Homebrew cask の雛形。Homebrew が読むのは別リポジトリ `Suemura/homebrew-tap` の `Casks/` に置いたもので、リリースのたびに、添付される `sha256` 記入済みのものをそちらへ写す。公証が無く、ビルド済みの `.app` では初回に止められるため、`preflight_steps` で利用者の手元の `build.sh` を叩く形にしてある（Homebrew の sandbox の中で動くので、`build.sh` が書き込めるのは出力先と一時ディレクトリだけで、ホームは読めない）。ここに書いた `version` が `VERSION` とズレると黙って古いものが配られるため、`lint.sh` が一致を検査する（bundle identifier が 3 箇所に散った件と同じ罠を、注意書きではなく機械で止めている）
- `.github/workflows/release.yml` — `v<版>` のタグで動き、`ci.yml` と同じ検査を通してから GitHub リリースを公開する。cask の雛形に GitHub の tarball の `sha256` を埋めた `dropvert.rb` と、`ci.yml` が検査して作った `Dropvert.zip` を添付する（雛形には書き戻さない。雛形も tarball に入るため、書くと値が変わる）。このファイルか雛形を変えた PR では、公開の手前までを試す。書き込み権限は公開の job だけに持たせ、その job ではリポジトリのコードを動かさない
- `lint.sh` — 静的チェックを 1 コマンドにまとめた開発用スクリプト。`bash -n` / shellcheck / shfmt / `osacompile`（AppleScript と JXA）/ `swiftc -typecheck` / `VERSION` と cask の整合を実行する。検査のみで、変換・削除・ビルドには関与せず、bundle にも同梱しない。shellcheck / shfmt が未インストールの環境では該当の層を `SKIP` して exit 0 を保つ（必須の開発依存を増やさないため）
- `tests/bundle.sh` — ビルドしたアプリに同梱した WebP ツールと、向き 1〜8 の画像の変換のテスト。PATH を同梱先と macOS 標準だけに絞り、依存先・署名・各形式の変換・動く GIF のフレーム数・画像の向き・途中で切れた画像・複数の画像を含むファイル・アプリのアイコンを見る。アプリは起動しない
- `tests/icon.swift` — `NSWorkspace.shared.icon(forFile:)` が返すアイコンを 16〜256px に描画し、元 PNG と比較する（16px に限り macOS 26 の外周差を最大1pxまで許容。同じ色差閾値で既定 droplet と砂嵐の対照画像を不合格にする）。CI で両 macOS 環境に対して実行する。アプリは起動しない
- `tests/cask.sh` — cask の雛形を実際にインストールするテスト。コミット済みの内容から GitHub と同じ形の tarball を作り、一時的な tap と一時ディレクトリを使って、`brew style`・インストール・`tests/bundle.sh`・アンインストールを通す。アプリは起動せず、利用者のアプリと設定には触れない。すでに cask で入れている環境では何もせずに失敗する
- `tests/zip.sh` — リリースで配る zip のテスト。検疫属性を付けて「アーカイブユーティリティ」で展開し、署名・版・各バイナリが macOS 15 で動く版か（`minos`）・`tests/bundle.sh` を見る。CI では macOS 15 で作った zip を最新の macOS で調べる。アプリは起動しない
- `THIRD_PARTY_LICENSES.txt` — 同梱する WebP ツールと、それに静的にリンクされたライブラリのライセンス。bundle にも入れる

ビルドには `swiftc`（Xcode か Command Line Tools）が必要です。設定ウィンドウをコンパイルするためで、実行時に増える依存はありません。対応するのは Apple シリコンだけなので、universal 化はせずネイティブアーキテクチャのみを作ります。

構文チェックのみ行う場合は `./lint.sh` を使います（`bash -n` / shellcheck / shfmt / `osacompile`（AppleScript と JXA）/ `swiftc -typecheck` をまとめて実行。shellcheck / shfmt は `brew install shellcheck shfmt`、無ければ `SKIP`）。個別に実行する場合:

```sh
osacompile -o /dev/null Dropvert.applescript
bash -n convert.sh && bash -n run.sh && bash -n build.sh
```

### 同梱している WebP ツール

`build.sh` が libwebp の公式バイナリ（macOS arm64）を取得し、`cwebp` と `gif2webp` を `Contents/Resources/webp/` に置きます。版と SHA-256 は `build.sh` の `webp_version` / `webp_sha256` に固定してあります。取得したものは `.cache/` に残し、使うたびに照合します。対応するのは Apple シリコンだけです。

版を上げる手順は CONTRIBUTING.md「同梱している WebP ツールの更新」にあります。

## 注意点

### 署名と bundle

- **ビルド後に bundle の中身を書き換えたら必ず再署名してください**。`osacompile` はアプリに ad-hoc 署名を付けます。その後 `Info.plist` や `Resources/` を変更すると署名が壊れ、`codesign --verify` が `invalid Info.plist (plist or signature have been modified)` を返す状態になります。この状態のアプリは macOS から不正扱いされ、**TCC の権限ダイアログが表示されないまま権限が拒否されます**（AppleEvents ならエラー -1743）。`build.sh` は最後に `codesign --force --sign -` を実行して検証まで行います
- **`Contents/Resources/` に置いた実行バイナリは通常のリソースとして封印されます**（`CodeResources` に `hash` / `hash2` だけが載り、`cdhash` を持つ nested code にはならない）。そのため `codesign --verify --deep --strict` は通ります。ただし bundle の署名より**前に**バイナリを個別に ad-hoc 署名してください。署名後に中身を差し替えると bundle の署名が壊れます（上の落とし穴と同じ）
- **`CFBundleIdentifier` を変えると通知の許可や LaunchServices の登録がリセットされます**。設定の保存先ドメインでもあるため、変更すると保存済みの設定も読めなくなります（`build.sh` の `bundle_id` と `Dropvert.applescript` の `prefsDomain` は必ず一致させること）
- **ダウンロードしたソースの検疫属性は、`cp` でアプリの中へ写ります**（`cp -X` を付けても残りました。macOS 26 で実測）。`build.sh` は署名の前に、作ったアプリに対してだけ `xattr -cr` を実行して外しています

### アイコン

- **macOS 26 では、ICNS を差し替えただけではアイコンが変わりません**。`osacompile` が既定のアイコンを `Assets.car` にも入れ、`Info.plist` の `CFBundleIconName` で指すためで、こちらが `CFBundleIconFile` より優先されます。`build.sh` は署名の前に両方を消しています
- **`Dropvert.icns` に 128px 未満の画像を足さないでください**。PNG のまま入れると（`icp4` `icp5` `ic11` など）、16px と 32px が砂嵐のように壊れて表示されます（macOS 15 と 26 で実測）。`iconutil` で作った ICNS は壊れませんが、macOS 26 では小さい表示だけ灰色の枠の中に縮んで表示されます。`sips` で読めても、表示が正しい証拠にはなりません。確かめるときは、ビルドしたアプリを `NSWorkspace.shared.icon(forFile:)` で取り出し、小さいサイズに描画してください

### ビルド環境と配布

- **Homebrew の `cwebp` を同梱しないでください**。libpng などの dylib に `/opt/homebrew` の絶対パスで依存しているうえ、`minos` がビルドした macOS と同じ版になるため、他の Mac では起動しません
- **Xcode のライセンスに同意していない環境では `/usr/bin/swiftc` も `xcrun` も落ちます**（`You have not agreed to the Xcode license agreements`）。Command Line Tools の `swiftc` は使えますが、`xcrun` 経由で SDK を解決できないため `-sdk /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk` を明示する必要があります。`build.sh` はこの順で自動的にフォールバックします
- **macOS 26 では、ビルドしただけのアプリは「このアプリケーションで開く」に出ません**。アプリを一度開くと LaunchServices に登録されて出ます（GitHub Actions で実測。`/Applications` へコピーしただけでも出ず、macOS 15 ではビルド直後から出ました）
- **配る zip は macOS 15 で作ってください**。`swiftc` も `osacompile` も、ビルドした macOS を `minos`（対応する最も古い macOS）にします。`minos` が新しくても起動は止められず、macOS 26 で作ったアプリは macOS 15.8 でも変換できましたが（実測）、新しい macOS にしか無い機能に依存しても気づけません。`droplet` の `minos` は 15.8 のように細かい版まで付くので、`tests/zip.sh` は 15 以下かどうかだけを見ています
- **ダウンロードしたアプリは初回に止められますが、「壊れている」にはなりません**（macOS 15 と 26 で実測）。検疫属性は zip から中のファイルすべてに写りますが、アプリ本体が許可されれば、同梱の `cwebp` / `Trim` / `Prefs` は属性が残ったままでも動きます。これは署名が正しいときの結果です。固める前と展開した後の両方で `codesign --verify` を通してください
- **GitHub の tarball は「`dropvert-<版>/`」のフォルダに包まれていて、Homebrew はそれを剥がしません**。cask から `build.sh` を直下のパスで呼ぶと見つからずに失敗します。タグ名の `v` はフォルダ名に付きません
- **cask の書き方は Homebrew の版上げで変わります**。`preflight do` と `url` の `verified:` は非推奨になり、`--no-quarantine` は無くなりました。リリース前に最新の Homebrew で `./tests/cask.sh` を通してください

### 静的チェックと CI

- **`gzip -dc x.tar.gz | git get-tar-commit-id` を `pipefail` の下で使わないでください**。`git` は先頭だけ読んで終わるので、正しい値が出ても `gzip` が SIGPIPE で落ち、全体が失敗になります。いったん `.tar` に展開してから渡してください
- **`lint.sh` は shellcheck / shfmt が無いと `SKIP` して exit 0 を返します**。CI でそのまま使うと「入っていないから緑」になるため、ワークフロー側で `command -v` による存在確認と、ログに `SKIP` が出たら失敗させる歯止めを置いています。`lint.sh` 側に strict モードを足していないのは、ローカルでは brew を必須にしたくないためです
