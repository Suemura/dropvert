# セキュリティの問題の報告

## 報告のしかた

**公開の Issue や Pull Request に、問題の詳細や再現用のファイルを載せないでください。**

1. [Security タブ](https://github.com/Suemura/dropvert/security)に「Report a vulnerability」ボタンがあれば、そこから非公開で報告してください
2. ボタンが無ければ、「セキュリティの問題を報告したい」とだけ書いた [Issue](https://github.com/Suemura/dropvert/issues/new) を作ってください。詳細を非公開で受け取る方法を返信します

報告には、macOS と Dropvert の版、再現の手順、起こりうる影響を含めてください。個人で開発しているため、返信までの日数は約束できません。

## 対象

修正は最新の `main` に入れ、新しい版として公開します。古い版には修正を配布しないので、[最新版](https://github.com/Suemura/dropvert/releases/latest)に更新してください。

たとえば次のような問題が対象です。

- 細工した画像やファイル名によって、意図しないコマンドが実行される
- 変換していないファイルが、削除・上書き・ゴミ箱への移動をされる
- ビルド時に取得する WebP ツールの検証をすり抜けられる

同梱している WebP ツール（libwebp）自体の脆弱性は、[libwebp の開発元](https://chromium.googlesource.com/webm/libwebp)へ報告してください。修正版への更新が必要なことは、このリポジトリの Issue で知らせてもらえると助かります。

## In English

Please do not put details in a public issue. If the [Security tab](https://github.com/Suemura/dropvert/security) shows a "Report a vulnerability" button, use it. Otherwise, open an issue that says only that you want to report a security problem, and we will reply with a private way to send the details. Only the latest release is supported.
