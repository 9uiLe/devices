# CLI と画面操作

## 開発環境

`./scripts/dev.sh` は Nix の Rust コンパイラ、Cargo、Rustfmt、Python を使い、バージョンは `flake.lock` で固定します。`./scripts/build-core.sh` は Nix の Cargo と Rust コンパイラ、取り込み済みの依存ライブラリでオフラインビルドします。Android 用シェルの `./scripts/check-toolchain.sh --android` は ADB、エミュレータ、API 32 ARM64 イメージを確認します。

## 画面操作と診断

左の一覧からセッションを開き、中央の映像で端末を操作します。ミラーをクリックするとタップになります。macOS 15 以降では、別のウィンドウから戻った最初のクリックやドラッグも端末に送ります。ドラッグすると、押した位置から離した位置まで、移動中の座標も端末に送ります。

端末の右にある外観ボタンを押すと、端末のライトとダークが切り替わります。録画ボタンを押すと録画が始まり、同じ位置の停止ボタンを押すと保存先を選べます。保存形式は iOS が MOV、Android が MP4 です。Android の録画ツールに上限がある場合、上限に達した時点で保存先を選べます。

`devices diagnose <device>` で、端末を操作せずに入力経路を確認できます。標準出力の JSON の `ready` が `false` なら終了コードは 1 です。GUI では端末右側の「入力の診断」で確認できます。アプリが実際に応答したかは操作後の表示を検証してください。[判定内容と制約](architecture.md#入力の診断)

iOS 27.0 のプレビューでは、ロック画面の下端中央から上にスワイプすると、消灯中なら画面を点灯してから操作を送ります。解除後も消灯が続く場合は、表示中のセッションで一度だけ自動復旧を試みます。復旧では再ロック、点灯、上へのスワイプを行います。パスコードは入力しません。ロックしたままの端末や E2E 実行中のセッションには介入しません。

プレビューを開く前から停止していた場合などは「入力の診断」→「画面を復旧」を使えます。CLI では診断が `checks.unlocked: true` と `checks.screenAwake: false` を返すときに `devices session recover-display "$session_id"` を実行します。

iOS のホーム、文字入力、要素検索は XCTest 補助プロセスを使うため、初回はビルドと起動を待ちます。[iOS の入力経路](architecture.md#ios-の入力)

CLI を移動する場合は、同じディレクトリに `Devices_DevicesCore.bundle` もコピーしてください。

[入力と映像の仕組み](architecture.md#ios-のライブ映像)・[単体の性能と計測](performance.md)・[4 台の計測](multi-device-performance.md)

## CLI で操作する

`$cli` は [README](../README.md#最初のセッション) で設定します。

一覧が返す `id` を `target` に設定してください。座標は iOS ではポイント、Android ではピクセルです。`describe` は iOS では XCTest の JSON、Android では UI Automator の XML を返します。文字入力は iOS ではキーボード配列に依存し、Android では印字可能な ASCII に対応します。

```sh
"$cli" screenshot "$target" screen.png
"$cli" diagnose "$target"
"$cli" describe "$target"
"$cli" tap "$ios_id" --label '一般'
"$cli" tap "$ios_id" --id 'advance'
"$cli" apps "$target"
"$cli" record "$target" 5 screen.mp4
"$cli" --help
```

iOS の `--id` は accessibilityIdentifier、`--label` は表示ラベルを完全一致で検索します。操作できる候補が一意に決まらない場合は失敗します。CLI の録画時間は 1〜30 秒です。

Android エミュレータに APK を入れるには `"$cli" install android:emulator-5558 ./app.apk` を実行します。同じパッケージの更新では、端末側のアプリデータを引き継ぎます。

`batch` はホーム操作や外観の変更を複数の端末で同時に実行します。結果は端末ごとの JSON で返り、一台でも実行できなかった場合は CLI が非ゼロで終了します。4 台の操作時間と処理の重なりは `scripts/e2e-group.py` で計測できます。

Rust と描画の境界は [端末グループの構成](architecture.md) を参照してください。

### Android の起動準備と再開

```sh
"$cli" avds prepare <template> [--full-hd]
"$cli" avds status <template> --json
"$cli" resume <android>
"$cli" session auto-pause <session-id> <on|off>
```

`<template>` や `<android>` は実際の名前や端末 ID に置き換え、角括弧は入力しません。[スナップショットの準備](sessions.md#android-のセッション専用スナップショット)と[自動一時停止](sessions.md#android-の自動一時停止)を確認してください。

### iOS の起動時間とメモリを調べる

`target` に管理対象の `simulator:<UDID>` を指定します。

```sh
"$cli" boot "$target" --measure
"$cli" inspect "$target"
"$cli" inspect "$target" --requires push,storekit,universal-links
```

`boot --measure` は起動前の状態と、起動完了を待つ `simctl bootstatus -b` の所要秒数を返します。起動済みの端末を再起動しません。

`inspect` は起動済みの端末から iOS ランタイム、プロセス数、メモリ使用量とサービスの登録状況を読み取ります。simslim のインストールは不要です。サービスの有効化や無効化、端末設定の変更は行いません。

`--requires` には `push`、`storekit`、`universal-links`、`icloud`、`widgets` をカンマ区切りで指定できます。必要なサービスが無効または未確認なら JSON を出力して非ゼロで終了します。登録が確認できても、通知の配信や購入などアプリの機能が動作するかは別途テストしてください。
