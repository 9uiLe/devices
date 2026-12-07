# Android 2 台の並列 E2E 状態遷移図

開発中の Android アプリを 1 回ビルドし、同じ APK を 2 台にインストールして E2E を行う例。端末モデルと Android システムイメージは共通で、AVD と端末内のデータは A と B に分ける。ADB サーバーはホスト上の 1 プロセスを共有する。 [Android のコマンドラインビルド](https://developer.android.com/studio/build/building-cmdline#build-an-apk) · [ADB の構成](https://developer.android.com/tools/adb#howadbworks)

## 開発からテスト終了まで

```mermaid
stateDiagram-v2
    direction TB
    state "ソース編集中" as Develop
    state "APK ビルド中" as Build
    state "デバッグ APK ビルド済み" as APK
    state "共有 ADB サーバー稼働中（TCP 5037）" as Server
    state Split <<fork>>
    state Installed <<join>>
    state TestSplit <<fork>>
    state "Android A の E2E 実行中" as TestA
    state "Android B の E2E 実行中" as TestB
    state TestDone <<join>>
    state "端末別の結果とログを保存済み" as Report
    state "エミュレータ停止済み" as Stop

    [*] --> Develop
    Develop --> Build : ./gradlew assembleDebug
    Build --> Develop : ビルド失敗
    Build --> APK : ビルド成功
    APK --> Server : adb start-server
    Server --> Split
    Split --> DeviceA
    Split --> DeviceB

    state "Android A · emulator-5558" as DeviceA {
        state "AVD A から起動中" as BootA
        state "起動確認済み" as ReadyA
        state "APK 導入済み" as AppA
        [*] --> BootA : emulator -avd A -port 5558
        BootA --> ReadyA : device かつ sys.boot_completed=1
        ReadyA --> AppA : adb -s emulator-5558 install -r
        AppA --> [*]
    }

    state "Android B · emulator-5560" as DeviceB {
        state "AVD B から起動中" as BootB
        state "起動確認済み" as ReadyB
        state "APK 導入済み" as AppB
        [*] --> BootB : emulator -avd B -port 5560
        BootB --> ReadyB : device かつ sys.boot_completed=1
        ReadyB --> AppB : adb -s emulator-5560 install -r
        AppB --> [*]
    }

    DeviceA --> Installed
    DeviceB --> Installed
    Installed --> TestSplit : 2 台とも install Success
    TestSplit --> TestA
    TestSplit --> TestB
    TestA --> TestDone : A の合否確定
    TestB --> TestDone : B の合否確定
    TestDone --> Report
    Report --> Stop : テスト用エミュレータを終了
    Stop --> [*]
```

各 E2E は担当端末でアプリを起動し、操作と状態確認を行う。起動や接続が期限切れになった場合、またはインストールが失敗した場合は、準備処理を止めて結果を残す。E2E を開始する条件は 2 台ともインストールに成功すること。`install -r` には同じ APK のパスを渡す。再インストール時に既存のアプリデータを引き継ぐ。 [ADB のインストールオプション](https://developer.android.com/tools/adb#pm)

## AVD・エミュレータ・ADB の状態

```mermaid
stateDiagram-v2
    direction TB
    state "停止中（AVD はディスク上）" as Stopped
    state "起動中・ADB 一覧に未表示" as Starting
    state "offline · ADB に応答なし" as Offline
    state "device · Android 起動確認待ち" as Connected
    state "Android 起動完了" as Ready

    [*] --> Stopped
    Stopped --> Starting : AVD と空きポートを指定して起動
    Starting --> Offline : 一覧に offline と表示
    Starting --> Connected : 一覧に device と表示
    Offline --> Connected : adbd が応答
    Connected --> Ready : sys.boot_completed=1
    Ready --> Offline : 一覧が offline に変化
    Ready --> Stopped : エミュレータを終了
    Starting --> Stopped : 起動失敗（AVD のロックやポート競合など）
```

| 対象 | Android A | Android B |
|---|---|---|
| AVD | A の設定とユーザーデータ | B の設定とユーザーデータ |
| ホスト側のエミュレータ | コンソール `5558`、ADB 通信用 `5559` | コンソール `5560`、ADB 通信用 `5561` |
| ADB クライアントの操作先 | `-s emulator-5558` | `-s emulator-5560` |
| ゲスト内のプロセス | A の `adbd` とアプリ | B の `adbd` とアプリ |

ホストの `adb` クライアントは呼び出しごとに終了する。ADB サーバーは 2 台の `adbd` への接続を管理し、エミュレータが停止しても稼働を続けられる。`adb devices -l` の `device` は ADB の接続状態を表す。テストでは、さらに端末ごとの `adb -s <シリアル> shell getprop sys.boot_completed` を確認する。 [ADB の接続状態](https://developer.android.com/tools/adb#devicestatus) · [エミュレータのポート](https://developer.android.com/studio/run/emulator-commandline#common) · [Devices の起動完了チェック](../e2e/device-fixtures.ts)

同じ AVD を同時に複数起動する場合は、2 台目以降に `-read-only` と別のポートを指定する。そのインスタンスで行った APK インストールやデータの変更は、終了時に破棄される。図の構成では別々の書き込み可能な AVD を使う。 [同じ AVD の複数起動](https://developer.android.com/studio/releases/emulator#28-0-16)

## Devices で検証済みの範囲

端末操作の E2E は、起動済みエミュレータで端末の検出、外観変更、設定アプリの起動、ホームへの復帰を検証する。開発中のアプリは `--android-app` で、エミュレータ 1 台と APK 1 個を指定して検証する。`devices` CLI 経由でインストール、起動、操作、画面確認を行う。 [実行手順](../README.md#開発中の-android-アプリを-e2e-で確認する)

別々の開発では、各 APK のビルドが完了した時点で担当 AVD の E2E を開始できる。上図の「両台がインストール済み」という開始条件は、一つのテストで両台に同じ APK を配る場合に適用する。検証用スクリプトは A のインストール完了後に B の APK をビルドし、各 AVD で別々に E2E を実行する。 [検証用スクリプト](../scripts/prove-android-app-e2e.sh)
