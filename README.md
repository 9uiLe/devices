# Devices

iOS シミュレータと Android エミュレータを Mac 上で表示・操作するツールです。CLI で端末をセッションに割り当て、Mac アプリで操作します。

## 必要な環境

Mac に Nix と Xcode 27（ビルド `27A266a`）、iOS 27.0 ランタイム（`24A434`）を用意します。Xcode が既定の場所以外にある場合は `DEVELOPER_DIR` を指定します。Android を使う場合は Android SDK ライセンスへの同意も必要です。

## ビルドと起動

リポジトリのルートで実行します。Android も使う場合は最初のコマンドを `./scripts/dev.sh --android` に替えます。

```sh
./scripts/dev.sh
./scripts/check-toolchain.sh
./scripts/build-app.sh
/usr/bin/xcrun swift build -c release --product devices
./scripts/run-app.sh
```

iOS ランタイムは `./scripts/check-toolchain.sh --ios`、Android のツールは Android 用シェルで `./scripts/check-toolchain.sh --android` でも確認できます。

## 最初のセッション

別のターミナルでも開発シェルに入り、CLI と管理対象の端末を確認します。Android を使う場合は、このターミナルでも最初のコマンドを `./scripts/dev.sh --android` に替えてください。Xcode や Android Studio で追加した端末は自動では取り込まれません。

```sh
./scripts/dev.sh
cli="$(/usr/bin/xcrun swift build -c release --show-bin-path)/devices"
"$cli" capacity
"$cli" list --json
```

利用できる iOS 端末がなければ追加します。登録済み iOS 端末の既定の上限は 4 台で、停止中も数えます。追加した端末はセッション終了後も残ります。機種とランタイムは `xcrun simctl list devicetypes` と `xcrun simctl list runtimes` で確認できます。

```sh
"$cli" add ios --name 'Devices iPhone' --device-type 'iPhone 17 Pro' --runtime com.apple.CoreSimulator.SimRuntime.iOS-27-0
```

空いている管理対象の iOS 端末を選んでセッションを開始し、起動を待ちます。`simulator:auto` は新規端末を作成せず、以前のアプリやデータを保持します。空きがなければエラーになります。

```sh
session_id=$("$cli" session start feature-a simulator:auto | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
"$cli" session wait "$session_id"
```

Android だけで始める場合は、`"$cli" avds` で確認した停止中の AVD 名と空きポートを指定します。両 OS で始める場合は、次の `session start` の `avd:` の前に `simulator:auto` を加えます。

```sh
session_id=$("$cli" session start feature-a avd:Pixel_API_32@5558 | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
"$cli" session wait "$session_id"
```

アプリの左側でセッションを開き、画面をクリックまたはドラッグして操作します。確保期限は 5 分で、`"$cli" session renew "$session_id"` で延長できます。`release` と期限切れは確保を終了しますが、端末の割り当ては残ります。作業後は `close` で割り当てを解除します。既存端末は起動したまま残り、専用 Android コピー内の変更は失われます。

```sh
"$cli" session close "$session_id"
```

## 詳しい使い方

- [端末の指定、予約、上限とセッションの管理](docs/sessions.md#cli-で端末を指定する)
- [Android と iOS のセッション専用端末](docs/sessions.md#android-のセッション専用スナップショット)
- [E2E の実行](docs/e2e.md#端末操作の-e2e-を実行する)・[フローの書き方](flows/README.md)
- [操作フローの設計](docs/devices-design.md)
- [CLI 操作と診断](docs/cli.md)
- [画面と CLI の仕様](docs/developer-spec.md)・[アーキテクチャ](docs/architecture.md)

コマンドの構文は `"$cli" --help` でも確認できます。
