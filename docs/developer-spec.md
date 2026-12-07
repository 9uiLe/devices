# Devices 開発者向け仕様書

Devices は、Mac から iOS シミュレータと Android エミュレータを表示・操作する。端末は CLI で追加し、`devices session start` でセッション名と対象端末を指定する。macOS アプリではセッションを選び、割り当てた端末のライブ画面を表示・操作する。端末構成の変更手順は [セッション](#セッション) を参照。

- [画面仕様](#画面仕様)
- [CLI リファレンス](#cli-リファレンス)
- [システム構成と技術スタック](#システム構成と技術スタック)
- [開発環境と検証](#開発環境と検証)

## 画面仕様

![左にセッション一覧、右に iOS と Android のライブ画面と端末別の操作ボタンが並んだ Devices のウィンドウ](images/devices-workspace.png)

画面は 2026 年 12 月 5 日に検証用のシミュレータとエミュレータで撮影した。左の **Devices E2E** が選択中のセッションで、右に割り当て済みの 2 台が表示されている。

### セッション一覧

- 通常のウィンドウは既定で 960 × 740 pt、最小で 720 × 560 pt。サイドバーは幅 224 pt で、上部に **セッション** を表示する。
- CLI で作成したセッションのうち、対応する 3 通りの端末構成を作成日時の降順で表示する。選択 ID が未設定の場合は、利用中のセッションで最も新しいものを開く。利用中のセッションがなければ、一覧の先頭を開く。一覧更新後も選択 ID を維持する。
- 各行は左に 1 行のセッション名、右に割り当てた端末の種類を示すアイコンを配置する。名前は `maxWidth: .infinity` で残りの幅を使い、アイコンとの間隔は 4 pt。
- iOS は Apple のシステムシンボル、Android は SwiftUI の `Canvas` で描くロボットのマークを使う。外枠付きの正円は直径 24 pt。両方ある場合は iOS を左、Android を右に置き、直径の 3 分の 1 に当たる 8 pt を重ねる。iOS のマークには円の中心を基準に左へ 0.5 pt、上へ 1 pt の視覚補正を適用する。
- 端末の検出やセッションの読み込みで問題が生じると、サイドバー下部の **検出時のメッセージ** に詳細が出る。セッション読み込みに一時的に失敗した場合は、取得済みの一覧を維持する。

セッション作成、更新、解放、エージェントの実行開始・終了は、CLI のプロセス間通知を受けて反映する。期限切れや強制終了など通知を伴わない変化は 2 秒周期で確認する。端末一覧は独立して検出する。検出後、起動中の端末またはセッションがあれば 0.5 秒、それ以外は 2 秒待って次の検出を行う。端末一覧と検出メッセージが前回と同じ場合は画面状態への代入を省く。セッションの起動表示は端末一覧が同じ場合も再判定する。 [画面実装](../Sources/DevicesApp/DevicesApp.swift) · [端末アイコン](../Sources/DevicesApp/SessionPlatformIcons.swift) · [セッション監視](../Sources/DevicesCore/DeviceSessions.swift)

### キャンバスと表示状態

キャンバス上部にはセッション名を表示する。右上の **エージェント使用中** は `session exec` の実行中、**利用期限切れ** は解放されていない確保が期限を過ぎた場合に表示する。通常の確保中と解放後のタイトル帯にはセッション名だけを表示する。起動要求の失敗詳細はタイトル帯の下に表示する。

| 割り当て | 表示 |
| --- | --- |
| iOS 1 台 | iOS の画面をキャンバス中央に表示する |
| Android 1 台 | Android の画面をキャンバス中央に表示する |
| iOS 1 台と Android 1 台 | CLI での指定順にかかわらず iOS を左、Android を右に表示する |

| 状況 | 表示と挙動 |
| --- | --- |
| 初回読み込み、セッションが空、一覧から未選択 | 順に **セッションを読み込み中**、**セッションがありません**、**セッションを選択** を表示する。空のときは `devices session start` を案内する |
| 指定した端末をまだ検出していない | セッションが起動処理中なら **起動中**、それ以外は **未検出**。起動要求中、または起動要求の送信後に準備未完了の端末がある場合は、セッション作成から 120 秒未満の間を起動処理中と判定する |
| 検出した端末の状態が `Booting`、または画面から起動を依頼した直後 | **起動中** のインジケーターを表示する |
| 検出した iOS シミュレータが停止中 | 停止状態のアイコンと **起動** ボタンを表示する。ボタンは起動要求を送り、端末を再検出する |
| 端末が起動済みで最初のフレームを待っている | インジケーターを表示する |
| ライブ映像の取得失敗 | iOS は GPU 経路の失敗後に AXe の映像を試す。Android は失敗後に最大 4 回再試行する。利用できるライブ経路が尽きると、PNG の定期取得に切り替える |
| 画面の取得エラー | **画面を取得できません** とツールのエラー詳細を表示し、定期取得を続ける |
| 操作または録画の失敗 | 操作は **操作を完了できませんでした**、録画は **録画を完了できませんでした** のダイアログに詳細を表示する |

既定のレイアウトでは、端末の枠と右側のアイコン操作列を表示領域に収め、プレビューの縦横比を保つ。端末名と **GPU ライブ映像**、**ライブ映像**、**画面を定期取得** などの取得状態は、プレビューのアクセシビリティ名で確認できる。セッション行には `session-<UUID>`、プレビューには `preview-<device-id>` の識別子を付ける。 [キャンバスと端末ビュー](../Sources/DevicesApp/DevicesApp.swift)

### 端末の操作

起動済みの端末では、画面の右側に次のアイコンを上から並べる。アイコンにカーソルを重ねると操作名を表示する。

| アイコン | 操作と条件 |
| --- | --- |
| 家 | **ホーム画面に戻る**。対象端末の入力ツールが利用可能なときに表示する |
| キーボード | **端末にテキストを入力**。入力ツールが利用可能なときに表示する。ポップオーバーで入力し、送信ボタンまたは Return で確定する |
| 半分塗った円 | **外観を切り替え**。端末の現在の外観を読み、ライトとダークを切り替える |
| カメラ | **PNG を保存**。保存先を選び、端末が返したフル解像度の PNG を保存する |
| 円の録画マーク | **録画を開始**。録画中は同じ位置に赤い **録画を停止** を表示する。**録画を準備中** と **録画を保存中** は操作を無効にする。停止後に保存先を選ぶ |

ミラー上のクリックと短い移動をタップとして送り、移動距離が 5 pt 以上なら開始点と終了点をスワイプとして送る。座標は表示中の画像に対する比率から端末の座標へ変換し、画面の範囲内に収める。縦横の向きが入力サイズと映像で異なるときは、変換時に幅と高さを入れ替える。iOS は AXe が返すポイント単位の画面寸法、Android は ADB が返すピクセル単位の画面寸法を使う。

GUI の録画形式は iOS が MOV（H.264）、Android が MP4。Android では `screenrecord` が時間制限の解除に対応するときに無制限を要求する。録画はエミュレータ側で動き、Mac アプリは ADB の一時切断後に状態の確認と停止を再開する。30 秒間再接続できない場合はエラーを表示する。エミュレータは Mac から約 40 秒間確認がない場合に録画を停止する。録画ツールが先に終了した場合も映像を取得できれば保存先を提示する。録画状態は端末 ID ごとにアプリ全体で管理する。 [録画の状態管理](../Sources/DevicesApp/WorkspaceRecordings.swift) · [Android の録画](../Sources/DevicesCore/AndroidRecording.swift)

## CLI リファレンス

`<値>` は必須、`[値]` は任意、`...` は繰り返しを表す。表のサブコマンドは `devices` に続けて実行する。

| 共通の引数 | 指定方法 |
| --- | --- |
| `<device>` | `devices list` の ID。iOS は `simulator:<UUID>`、Android は `android:emulator-<ポート>` |
| `<session-id>` | `devices session start` または `devices session list` の JSON に含まれる UUID の `id` |
| 座標 | 左上を原点とする 0 以上の整数。iOS は pt、Android は px。CLI は `UInt32` の範囲を検証する |
| 名前、文字、パス、URL | 空白やシェルの特殊文字を含む場合は、引数を引用符で囲んで一つの値として渡す |

通常の成功は終了コード 0、入力や処理の失敗は標準エラーに `devices:` で始まる診断を出して終了コード 1 を返す。`session exec` は外部コマンドの終了コードを返す。JSON を出力するコマンドでは、終了コードも確認する。`list --json` は検出の部分失敗を `issues` に収め、取得済みの端末を返す。 [CLI エントリーポイント](../Sources/DevicesCLI/main.swift) · [セッションコマンド](../Sources/DevicesCLI/SessionCommands.swift)

### ヘルプ、検出、起動

| 構文 | パラメータ、実行結果 |
| --- | --- |
| `devices`、`devices help`、`devices --help`、`devices -h` | ヘルプを標準出力に表示する |
| `add --help`、`add -h`、`add <ios\|android\|both> --help` | 端末を追加する 3 通りの構文を標準出力に表示する。モード指定後も `-h` を使える |
| `list [--json]` | CLI が追加した管理対象の端末を表示する。既定は `id`、`state`、`name` のタブ区切り。検出メッセージは標準エラー。 `--json` は `{ "devices": [...], "issues": [...] }` を返す。端末ごとに `id`、`identifier`、`name`、`platform`、`state`、`isReady` が含まれる |
| `capacity` | 引数なし。`settingsPath` と `ios`・`android` の `used`、`limit`、`remaining` を JSON で返す |
| `avds` | 引数なし。Android SDK に登録したテンプレート名を 1 行ずつ表示する |
| `add ios --name <name> --device-type <type> --runtime <ios-runtime>` | iOS シミュレータを 1 台作成して起動する。 `--device-type` と `--runtime` の代わりに `--clone <simulator>` を指定すると、停止中の管理対象を複製して起動する |
| `add android --avd <template> --port <port> [--cold]` | Android を 1 台起動する。ポートは 5554〜5682 の偶数。通常起動では、同じポートで同じ AVD の管理対象インスタンスが稼働中なら再利用する。`--cold` はスナップショットを読み込まずに起動する。対象が稼働中の場合は先に `shutdown` が必要 |
| `add both --name <name> --device-type <type> --runtime <ios-runtime> --avd <template> --port <port> [--cold]` | iOS と Android を 1 台ずつ用意する。iOS 側は `--clone <simulator>` も使える |
| `boot <device> [--no-wait]` | iOS シミュレータ用。既定は `simctl bootstatus -b` で起動完了を待つ。 `--no-wait` は未起動なら起動要求を送り、起動完了を待たずに戻る |
| `shutdown <device>` | iOS は `simctl shutdown`、Android は `adb emu kill` を実行する。iOS が停止済みならそのまま成功する |

iOS の端末タイプは `xcrun simctl list devicetypes` で確認する。ランタイムは `xcrun simctl list runtimes` にある `com.apple.CoreSimulator.SimRuntime.iOS-` で始まる ID を指定する。`--clone` には `devices list` にある iOS の ID を渡す。`--name` は空白のみの名前と `-` 始まりの名前を拒否する。

Android の `<template>` は `devices avds` で確認する。名前の先頭は英数字または `_`、続きには `.` と `-` も使える。AVD の一覧取得と起動には `ANDROID_HOME` または `ANDROID_SDK_ROOT` に SDK の絶対パスが必要。起動時は GUI ウィンドウと音声を無効にし、ホスト GPU、`-read-only`、`-no-snapshot-save` を使う。管理対象外のプロセスが占有するポートは拒否する。起動時には最大 30 秒を目安に、指定したポートで AVD 名が確認できるまで待つ。 [Android 起動の実装](../Sources/DevicesCore/DeviceSessions.swift) · [Android Emulator の起動オプション](https://developer.android.com/studio/run/emulator-commandline)

`add` は端末の起動完了後に `ios` または `android` キーで ID を JSON に出力する。セッションの作成は `session start` が行う。`add both` は Android のコンソールを確認してから iOS を作成・起動し、その後 Android OS の起動完了を確認する。Android OS の起動確認では `sys.boot_completed` を最大 180 秒監視する。途中で失敗した場合は、それまでに確定した ID があれば JSON に出力し、終了コード 1 を返す。例えば iOS の台数上限に達していても、先に起動した Android は残る。残った端末は `devices list` で確認して再利用できる。 [追加コマンドの実装](../Sources/DevicesCLI/AddCommands.swift)

`~/Library/Application Support/Devices/Capacity.json` の `iosSimulators` と `androidInstances` に 0 以上の整数を指定する。ファイルがなければそれぞれ 4 と 2。読み取れない場合はエラーで停止する。iOS は `ManagediOS.json` に記録があり CoreSimulator に残っている UUID を、停止中やランタイムが利用できない端末も含めて数える。Android は `ManagedAndroid.json` に記録した PID とプロセス開始時刻を照合して数え、一覧と操作ではそのプロセスによるコンソールポートの保持も確認する。ADB の一時切断中も使用枠を維持する。 [管理情報の実装](../Sources/DevicesCore/ManagedDevices.swift)

`add` と、Android の新しいインスタンスを起動する `session start … avd:…` に同じ台数制限を適用する。台数確認と追加要求はプラットフォームごとに排他実行する。ロックと上限はセッション保存先の `DEVICES_SESSION_HOME` と独立している。上限に達した場合、新規追加は使用数と上限を標準エラーに表示し、終了コード 1 を返す。追加枠がなくても既存端末は再利用できる。iOS を停止しても枠を使い続ける。Android は管理対象プロセスの終了後に枠が空く。 [上限の実装](../Sources/DevicesCore/DeviceCapacity.swift)

### セッション

| 構文 | パラメータ、実行結果 |
| --- | --- |
| `session start [--name] <name> <device-or-avd> [<device-or-avd>]` | 名前と端末指定を渡す。指定できるのは iOS 1 台、Android 1 台、または各 1 台。名前の前後の空白を除き、空の名前を拒否する。名前が `simulator:`、`android:`、`avd:` で始まる場合は `--name` で明示する。Android は通常の端末 ID または `avd:<テンプレート名>@<ポート>` で指定できる |
| `session list` | 管理対象の端末を使う方式で作成した保存済みセッションを、作成日時の降順で JSON 配列として返す。実行中のエージェントの有無を含む |
| `session wait <session-id>` | 割り当てた全台が利用可能になるまで待ち、セッションを JSON で返す。監視ループの期限は 180 秒。起動要求が失敗していれば保存済みの理由を返す |
| `session renew <session-id>` | 既存の割り当てに競合がないことを確認し、確保期限を実行時点から 5 分後に設定する。更新済みセッションを JSON で返す |
| `session release <session-id>` | 確保期限を取り除き、更新済みセッションを JSON で返す。端末が起動していればアプリで引き続き閲覧できる。エージェントの実行中はロック競合として失敗する |
| `session exec <session-id> -- <command> [args...]` | `--` でセッション ID と外部コマンドを区切る。コマンド名と残りの引数を `/usr/bin/env` 経由で実行する。コマンド名は `-` 始まりと `=` を含む値を拒否する。実行中は確保を 30 秒周期で更新し、終了処理で確保を解放する |

`start` は端末の組み合わせを検証し、5 分間の確保を記録してから起動要求を並行実行する。同じプラットフォームの 2 台指定や 3 台以上の指定は、確保と起動の前に終了コード 1 で拒否する。既存の Android エミュレータ ID は一覧から選ぶ。`avd:` で新たに起動する場合は、`add android` と同じ AVD 名の規則とポート範囲を使う。起動要求が失敗した場合、確保は残り、CLI は `startup.failed` を含むセッション JSON を出力して終了コード 1 を返す。作業を取りやめる場合は、出力された ID で `session release` を実行する。起動完了を待つには `session wait` を使う。

割り当てる端末はセッション作成時に確定する。端末を追加または変更する場合は、実行中の `session exec` があれば終了を待ち、`session release <session-id>` で解放する。その後、必要な端末をすべて指定して `session start` を実行する。新しいセッションには別の UUID が付く。

セッション JSON の主要項目は `id`、`name`、`members`（端末の `id` と `name`）、`createdAt`、`startup`。同名セッションの区別には UUID の `id` を使う。 `leaseUntil` は確保中または期限切れの場合に含まれる。 `startup` は `requesting`、`submitted`、`failed` のいずれかをキーに持つ。 `hasAgentCommand` は一覧取得時にロック状態から算出する。CLI の日付は ISO 8601、ディスク上の JSON の日付は Foundation の基準日からの秒数。

`session exec` の子プロセスには INT、TERM、HUP を転送する。子プロセスがシグナルで停止した場合は 128 にシグナル番号を足した値を返す。親プロセスが強制終了して解放処理を実行できない場合は、最後に更新した期限まで確保が残り得る。コマンド実行前に端末の準備完了を待つフローでは、先に `session wait` を呼ぶ。 [セッションコマンド](../Sources/DevicesCLI/SessionCommands.swift) · [端末の確保と起動](../Sources/DevicesCore/DeviceSessions.swift)

### 端末操作とアプリ操作

| 構文 | パラメータ、実行結果 |
| --- | --- |
| `describe <device>` | 現在の UI ツリーを標準出力に返す。iOS は AXe の JSON、Android は UI Automator の XML |
| `tap <device> <x> <y>` | 座標を指定してタップする |
| `tap <device> --label <label>` | iOS シミュレータ用。AXe にアクセシビリティラベルを渡してタップする |
| `swipe <device> <x1> <y1> <x2> <y2>` | 開始座標と終了座標を指定する。スワイプ時間は利用する入力ツールの既定値 |
| `home <device>` | iOS は AXe のホーム操作、Android は ADB の `KEYCODE_HOME` を送る |
| `type <device> <text>` | 現在フォーカスされている入力欄に文字を送る。iOS は UTF-8 の一時ファイルを AXe に渡し、入力できる文字はキーボード配列に依存する。Android は印字可能な ASCII（32〜126）を受け付ける |
| `appearance <device> <light\|dark>` | 指定した外観を設定する。iOS は `simctl ui ... appearance`、Android は `cmd uimode night` を使う |
| `apps <device>` | インストール済みアプリを ID 順に並べた JSON 配列を返す。要素は `id` と任意の `name`。iOS 側は `devicectl device info apps`、Android 側は `pm list packages` |
| `install <device> <apk-path>` | Android 用。実在する通常ファイルで拡張子が `.apk` のものを渡す。 `adb install -r` を呼び、同じアプリの更新時は端末内のアプリデータを保持する |
| `launch <device> <app-id>` | iOS は bundle ID、Android は package 名を渡す。ID は英数字・ピリオド・ハイフン・アンダースコアを使え、先頭のハイフンは不可。Android は MAIN と LAUNCHER の Activity を解決して起動する |
| `open-url <device> <url>` | `https:` などスキームのある URL を対象端末に渡す。iOS は `simctl openurl`、Android は `ACTION_VIEW` を使う |

上の端末操作コマンドは `<device>` を使って個別に呼べる。セッションの確保は、セッション経由での重複割り当てを防ぐ仕組みとして扱う。 [端末操作の実装](../Sources/DevicesCore/Devices.swift) · [ホーム、座標入力、外観の実行](../Rust/DevicesCore/src/lib.rs) · [Android Debug Bridge](https://developer.android.com/tools/adb)

### 画像、動画、フレーム計測

| 構文 | パラメータ、実行結果 |
| --- | --- |
| `screenshot <device> <output.png>` | 拡張子が `.png` の出力パスを渡す。iOS は `simctl io ... screenshot`、Android は `adb exec-out screencap -p` で取得する。PNG のシグネチャを検証し、指定先へ原子的に書き込む。成功時は出力パスを表示する |
| `record <device> <seconds> <output.mp4>` | 秒数は 1〜30 の整数。拡張子は `.mp4`。同名ファイルが存在する場合はエラー。iOS は `devicectl device capture screen-record`、Android は `screenrecord --time-limit` を使い、成功時は出力パスを表示する |
| `measure-mirror <device> <seconds>` | iOS シミュレータ用。計測秒数は 1〜60 の整数。1 秒のウォームアップ後に IOSurface の到着を計測する。JSON の項目は `seconds`、`frames`、`fps`、`medianIntervalMS`、`p95IntervalMS`、`maximumIntervalMS`、`width`、`height`。計測にはフレームが 2 枚以上必要なので、対象画面を動かしておく |

CLI の `record` と macOS アプリの録画ボタンは別の録画経路を使う。固定ツールチェーンの iOS 27.0 シミュレータで `apps` の JSON と、`record` の動画を確認した。iOS の CLI 録画はファイル名に `.mp4` を要求するが、1 秒指定で実際に取得したファイルのコンテナは QuickTime（`ftyp` のブランドは `qt`）だった。 [キャプチャ実装](../Sources/DevicesCore/Devices.swift) · [フレーム計測](../Sources/DevicesCLI/FrameMeasurement.swift)

### 複数台の一括操作

`batch <home|light|dark> <device>...` は一つの操作と、重複のない端末 ID を 1 つ以上受け取る。複数台の場合は端末ごとにワーカーを使い、結果を指定順の JSON 配列で出力する。

| 項目 | 内容 |
| --- | --- |
| `member` | 対象の `id` と `name`。一覧にない ID は、その値を名前にも使う |
| `outcome.completed` | 対象の子プロセスが成功 |
| `outcome.unavailable.reason` | 端末が一覧にない、準備中、必要なツールがないなど、実行前の条件で停止 |
| `outcome.failed.reason` | 実行した子プロセスがエラーを返した理由 |
| `startedAfterMs`、`finishedAfterMs` | 共通の計測起点から実行開始・終了までの経過 ms。実行前に停止した場合は省略 |

全台で成功した場合は終了コード 0。端末別の失敗があれば、結果配列を出力してから終了コード 1 を返す。重複 ID などバッチ全体の入力が無効な場合はエラーで終了する。各端末の操作結果は独立して確定する。 [バッチ CLI](../Sources/DevicesCLI/main.swift) · [結果型](../Sources/DevicesCore/RustCore.swift) · [ワーカーと実行前の条件検証](../Rust/DevicesCore/src/lib.rs)

## システム構成と技術スタック

```mermaid
flowchart LR
    CLI["DevicesCLI<br/>Swift"] --> Core["DevicesCore<br/>Swift"]
    GUI["DevicesApp<br/>SwiftUI と AppKit"] --> Core
    Core --> Store["セッション JSON とファイルロック"]
    Core --> Rust["Rust 静的ライブラリ<br/>C ABI"]
    Rust --> Tools["simctl・devicectl・AXe・adb・emulator"]
    GUI --> IOS["iOS<br/>CoreSimulator → IOSurface → Metal"]
    GUI --> Android["Android<br/>adb → RGB888 → CALayer"]
```

### ターゲットと責務

| ターゲット | 技術と責務 |
| --- | --- |
| `DevicesCLI` | Swift の実行ファイル `devices`。コマンド行の構文、必須値と値域、標準出力の整形、終了コードを扱う |
| `DevicesApp` | SwiftUI のウィンドウ、一覧、キャンバス、ボタンを提供する。AppKit をアプリライフサイクル、保存ダイアログ、ネイティブ描画ビューに使う |
| `DevicesCore` | Foundation の `Codable`、`Process`、ファイル API と、Swift Concurrency、Dispatch、Darwin の API を使う。セッション管理、端末操作、録画ライフサイクル、Rust 呼び出しの共通層 |
| `RustDevicesBridge` | C のヘッダーを Swift に公開するターゲット。Rust 静的ライブラリのハッシュをビルドに取り込み、Rust の変更時に SwiftPM がバイナリを更新できるようにする |
| `devices-core` | Rust 2024 edition の `staticlib`。端末の検出と照合、操作の準備、子プロセス実行、並列バッチを扱う。直接依存は `serde 1.0.229`（derive を使用）と `serde_json 1.0.154` |
| `SimulatorDisplay` | ARC を有効にした Objective-C ターゲット。CoreSimulator の非公開フレームバッファ API を動的に読み込み、表示コールバックを登録する |

SwiftPM のマニフェストは Swift tools 6.0、macOS 14 以上を指定する。画面の状態には SwiftUI の `@State` と、端末別録画の `@Observable` を使う。端末横のボタンは macOS 26 以降で `GlassEffectContainer` と `glassEffect` を使い、それ以前はカプセルの背景で描く。ビルド時に選ぶ Xcode と iOS ランタイムは開発環境の表に記載する。 [SwiftPM のターゲット定義](../Package.swift) · [ボタン描画](../Sources/DevicesApp/CapsuleControls.swift) · [SwiftUI](https://developer.apple.com/documentation/swiftui/) · [Rust の依存バージョン](../Rust/DevicesCore/Cargo.lock)

Swift は制御リクエストを JSON にして C ABI の `devices_core_call` に渡す。Rust は `serde` で型へ復元し、構造化された結果を `serde_json` で直列化する。JSON と PNG などのバイナリは、ポインタ、バイト長、エラーフラグの組で返す。Swift は成功時の結果バイトを `Data` に引き取り、破棄時に `devices_core_free` を呼ぶ。ライブ映像は各 OS の描画経路で直接受け取る。 [Swift 側 FFI](../Sources/DevicesCore/RustCore.swift) · [C ABI と Rust 実装](../Rust/DevicesCore/src/lib.rs) · [Serde](https://serde.rs/) · [serde_json](https://github.com/serde-rs/json)

### セッション共有と排他

- CLI と GUI は macOS ユーザーの Application Support 配下にある `Devices/Sessions` を共有する。絶対パスの `DEVICES_SESSION_HOME` を優先し、GUI の `DevicesSessionHome` は環境変数に指定がない場合の上書き先。ファイル名は `<session-id>.json` で、書き込みは原子的に行う。
- `claims.lock` は端末 ID の重複照合とセッションの保存を一つの区間で守る。 `agent-<session-id>.lock` は実行中の外部コマンドを保護する。端末の起動要求は確保の保存後に処理し、Android の新規起動は macOS ユーザー単位の上限ロックで直列化する。
- CLI は保存と必要なロック解放の後に Darwin 通知を送る。GUI は通知から `AsyncStream` を介して最新のセッションを取得する。使用中のロックが外れるなどファイル書き込みを伴わない変化も定期確認の対象になる。
- Rust のバッチは、準備できた端末の操作をプロセス内で端末 ID ごとに直列化する。異なる端末のワーカーは並行実行する。Android のキャンバスでは、同じポートに別の AVD が立ち上がった場合に取り違えないよう、ID に加えて取得した AVD 名を照合する。

[セッション保存・監視](../Sources/DevicesCore/DeviceSessions.swift) · [Darwin 通知の実装](https://github.com/apple-oss-distributions/Libnotify) · [Rust のバッチ実装](../Rust/DevicesCore/src/lib.rs)

### iOS の入力と描画

Apple の `xcrun simctl` は端末の検出、起動・停止、複製、アプリや URL の起動、PNG、GUI の動画録画、外観設定を担う。AXe 2.2.0 は iOS シミュレータへのホーム操作・タップ・スワイプ・文字入力と UI ツリー取得を担当する。CoreSimulator の非公開インターフェースと AXe の両方が Xcode やランタイムの互換性に関わる。 [CLI とツールの接続](../Sources/DevicesCore/Devices.swift) · [SimulatorDisplay](../Sources/SimulatorDisplay/SimulatorDisplay.m) · [AXe 2.2.0](https://github.com/cameroncooke/AXe/releases/tag/v2.2.0)

描画では CoreSimulator のディスプレイコールバックから `IOSurface` を受け取る。 `SurfaceMailbox` に最新フレームを保持し、MetalKit の `MTKView` で Core Image の `CIContext` から Metal の描画テクスチャに描く。フレームの到着はネイティブビューの描画を駆動し、SwiftUI の画面状態には主にサイズの変化を通知する。GPU 経路が失敗した場合は AXe の映像、続いて PNG の定期取得を試す。 [iOS 映像取得](../Sources/DevicesCore/SimulatorFrames.swift) · [ネイティブ描画](../Sources/DevicesApp/SurfaceCanvas.swift) · [IOSurface](https://developer.apple.com/documentation/iosurface/) · [Core Image の CIContext](https://developer.apple.com/documentation/coreimage/cicontext)

### Android の入力と描画

Android SDK の Emulator が AVD を実行し、Platform-Tools の ADB が端末との入出力を担当する。検出は `adb devices -l` を起点に行い、オンラインの端末で `sys.boot_completed=1` を確認して利用可能と判定する。入力は `adb shell input`、UI ツリーは `uiautomator dump`、PNG は `screencap`、動画は `screenrecord` を使う。 [端末検出](../Rust/DevicesCore/src/lib.rs) · [端末操作](../Sources/DevicesCore/Devices.swift) · [Android Debug Bridge](https://developer.android.com/tools/adb)

GUI の定期検出は、コンソールを保持する管理対象の Android がある場合に毎回 ADB 接続一覧を取得する。ADB の実行ファイル、管理対象プロセス、オンラインの接続 ID が同じ場合は、確認済みの起動状態を最長 10 秒間再利用する。起動確認が未完了の場合や接続 ID を取得できない場合は毎回確認する。CLI は検出のたびに起動状態を確認する。 [Android の端末検出](../Rust/DevicesCore/src/lib.rs) · [GUI の検出呼び出し](../Sources/DevicesApp/DevicesApp.swift)

ライブ映像は `screenrecord --output-format=frames` が出力する RGB888 を ADB 経由で読む。長辺の上限は単体表示で 640 px、ペア表示で 512 px。配信用の幅と高さは偶数にそろえる。受信側はストリームごとに 20 バイトのヘッダーバッファと RGB 色空間を再利用し、各フレームの寸法、行サイズ、ピクセル形式を検証して Core Graphics の `CGImage` を作る。 [Android のフレーム取得](../Sources/DevicesApp/AndroidFrames.swift)

`AsyncThrowingStream` で未処理の最新フレームを 1 件保持し、`CALayer.contents` に設定する。レイヤー作成時に `contents` の暗黙アニメーションを無効にする。同じレイヤーに最新フレームが残っていれば再設定を省く。画面の向きや寸法は約 3 秒ごとに確認し、変化時に映像を取り直す。フル解像度の PNG 保存には別の取得経路を使う。 [CALayer への表示](../Sources/DevicesApp/SurfaceCanvas.swift) · [プレビューの更新](../Sources/DevicesApp/DevicesApp.swift)

フレーム受信後にストリームの出力が閉じると、250 ms 後に開き直す。開始や受信に失敗すると 1 秒後に再試行し、フレームを受信した時点で連続失敗回数をリセットする。連続で 5 回失敗した場合は、PNG の定期取得に切り替える。ライブ映像と録画は別のプロセスで動く。 [プレビューの再接続](../Sources/DevicesApp/DevicesApp.swift) · [録画の動作](#端末の操作)

## 開発環境と検証

### 固定されているツール

| 項目 | プロジェクトの固定値と用途 |
| --- | --- |
| ホスト | Nix のターゲットは `aarch64-darwin`（Apple Silicon）。アプリの宣言上の最小バージョンは macOS 14 |
| Xcode / Swift | Xcode 27.0 ビルド `27A266a`、このツールチェーンで Swift 6.4。iOS Simulator ランタイムは 27.0 ビルド `24A434` |
| Rust / Cargo | Nix シェルで `rustc 1.99.1`、`cargo 1.99.0`、Rustfmt を供給する。ビルドスクリプトは `DEVICES_RUSTC` と `DEVICES_CARGO` が指す Nix ストア内の実行ファイルを呼び出す。依存は `Cargo.lock` から Nix が供給する |
| Android SDK | Android 32 の Google APIs ARM64 イメージ、Build Tools `37.0.0`。固定シェルで Platform-Tools の ADB `37.0.3`、Emulator `37.3.10` |
| AXe | `2.2.0`。Nix がハッシュ固定の配布物を取得する |
| E2E | Node.js `24.22.3`、pnpm `11.29.0`、`e2e 0.26.1`、`@e2e-dev/desktop 0.1.1`。TypeScript のシナリオを実行し、デスクトップ検証では macOS アクセシビリティツリーを使う |
| 検証用補助ツール | Python `3.14.10` は Android の UI XML 読み取りや計測、JDK 17 はテスト用 APK の Java コンパイルと署名準備に使う |

Nixpkgs のリビジョンを `flake.lock` に固定する。SwiftPM が参照する Rust ライブラリは、`scripts/build-core.sh` が `--locked --offline` で `.build/rust/release/libdevices_core.a` に作る。 `scripts/build-app.sh` は Xcode のビルド番号を照合し、SwiftPM の Release 実行ファイルを `.build/Devices.app` に入れてローカル用のアドホック署名を付ける。生成するアプリはバージョン `0.2.0`、ビルド番号 `2`。E2E の Node 依存は pnpm のロックファイルと Nix の取得ハッシュで固定する。 [環境定義](../flake.nix) · [Nixpkgs の固定](../flake.lock) · [アプリのビルド](../scripts/build-app.sh) · [E2E 依存宣言](../e2e/package.json) · [デスクトップエンジン](https://e2e.com/examples/macos)

### ローカルで起動して操作する

リポジトリルートで `./scripts/dev.sh --e2e` を実行し、開いた Nix シェルで以下を実行する。

```sh
./scripts/check-toolchain.sh
./scripts/check-toolchain.sh --ios
./scripts/check-toolchain.sh --android
./scripts/build-app.sh
/usr/bin/xcrun swift build -c release --product devices
cli="$(/usr/bin/xcrun swift build -c release --show-bin-path)/devices"
./scripts/run-app.sh
"$cli" list --json
```

一覧から取得した ID を `ios_id` と `android_id` に入れ、次のように実行する。`session_id` には 1 行目が返した JSON の `id` を使う。

```sh
"$cli" session start "ログイン動作確認" "$ios_id" "$android_id"
"$cli" session wait "$session_id"
"$cli" session exec "$session_id" -- ./scripts/test-e2e.sh --android-app \
	"$android_id" ./app.apk com.example.app ./scenario.json
```

最後の行は Android APK 用 E2E の例。セッションに割り当てた Android の端末 ID を渡す。手動で操作する場合は `session wait` の後で GUI を使い、作業後に `session release "$session_id"` を実行する。

| 設定 | 適用先 |
| --- | --- |
| `./scripts/dev.sh` | Rust/Cargo、AXe、Python を使う基本の Nix シェル |
| `./scripts/dev.sh --android` | 基本シェルに Android SDK、ADB、Emulator、JDK 17 を追加する |
| `./scripts/dev.sh --e2e` | Android 用シェルに Node.js、pnpm、固定の E2E 依存を追加する |
| `DEVELOPER_DIR` | `xcrun` や CoreSimulator で使う Xcode を指定する |
| `DEVICES_AXE`、`DEVICES_ADB` | 実行ファイルの絶対パスを指定する。 `run-app.sh` が GUI に引き継ぐ |
| `ANDROID_HOME`、`ANDROID_SDK_ROOT` | AVD 起動時に使う SDK の場所。ADB の探索候補にも使う |
| `DEVICES_SESSION_HOME` | CLI とアプリで共有するセッション保存先の絶対パス。E2E は実行ごとに隔離する |
| `DEVICES_FRAME_PROBE=1` | `.build/Devices.app/Contents/MacOS/DevicesApp` の環境に設定する。iOS の Metal へ送ったフレームと Android の `CALayer.contents` に設定したフレームを、端末ごとに約 5 秒単位の JSON として標準エラーへ出力する |

[開発シェル](../scripts/dev.sh) · [ツールの検査](../scripts/check-toolchain.sh) · [GUI への環境変数引き継ぎ](../scripts/run-app.sh) · [GUI のフレーム計測](../Sources/DevicesApp/PreviewFrameProbe.swift)

### E2E の入口

| 入口 | テスト対象と引数 |
| --- | --- |
| `test-e2e.sh IOS_ID_1 IOS_ID_2 ANDROID_ID_1 ANDROID_ID_2` | iOS と Android の 2 台ずつをプラットフォーム別のテストプロセスに割り当てる |
| `test-e2e.sh --paired IOS_ID ANDROID_ID ...` | iOS・Android を 1 台ずつ同じセットにする。複数セットは別プロセスで並行実行する |
| `test-e2e.sh --four-device IOS_ID_1 IOS_ID_2 ANDROID_ID_1 ANDROID_ID_2` | CLI の `batch` に iOS 2 台と Android 2 台を渡し、4 台の操作区間が重なることを受領 JSON で確認する |
| `test-e2e.sh --desktop IOS_ID_1 IOS_ID_2 ANDROID_ID_1 ANDROID_ID_2` | 各プラットフォームの引数の順番で 1 台ずつ組にして、2 セットを並行して検証する |
| `test-e2e.sh --desktop --paired IOS_ID ANDROID_ID ...` | CLI の割り当てを独立した macOS アプリで開き、セッションの自動更新とデバイス別の操作・映像を確認する。`DEVICES_E2E_SCREENSHOT=1` でキャンバスのスクリーンショットも保存する |
| `test-e2e.sh --desktop-app ios IOS_ID`、`--desktop-app android ANDROID_ID` | 単一の端末を割り当て、ライブ入力、保存、解放まで Devices の画面から検証する |
| `test-e2e.sh --desktop-app paired IOS_ID ANDROID_ID`、`--desktop-app all IOS_ID ANDROID_ID` | `paired` は各 1 台を割り当てる。`all` は iOS 単体、Android 単体、ペアを独立したアプリとセッション保存先で順に実行する |
| `test-e2e.sh --desktop-app diagnostics` | ADB が見つからない環境で **検出時のメッセージ** を開閉し、原因が表示されることを確認する |
| `test-e2e.sh --desktop --doctor`、`test-e2e.sh --list` | デスクトップ実行環境の検査、またはテストの一覧取得 |
| `test-e2e.sh --android-app ANDROID_ID APK PACKAGE SCENARIO` | 起動済み Android に `APK` をインストールし、`PACKAGE` のアプリを起動する。`SCENARIO` は初期画面のテキスト `initial` と、操作対象 `tap` および結果テキスト `expect` を持つ `steps` の JSON ファイル。各テキストには 1 文字以上、`steps` には 1 件以上を指定する。UI XML から対象の座標を解決してタップし、最後に PNG を保存する |

リポジトリルートで `./scripts/dev.sh --e2e ./scripts/test-e2e.sh ...` として呼び出す。起動済みの検証用端末を `devices list` の ID で指定する。iOS は `simulator:<UUID>`、Android は `android:emulator-<ポート>` を渡す。同一実行内で同じ端末を複数回指定した場合や、端末が `devices list` にない場合はテストを開始せずエラーにする。実行結果、トレース、取得した画像は `.build/e2e-run.*/<suite>/artifacts` に記録される。デスクトップ検証ではアプリのバンドル ID、対象端末、セッションの保存先をテストごとに指定する。実行元アプリには macOS のアクセシビリティ許可、スクリーンショットの取得には画面収録の許可が必要。

`--desktop-app` は割り当てたライブ画面、ミラー経由の入力、PNG と動画の保存、セッション解放後の表示を検証する。`DEVICES_E2E_SCREENSHOT=1` でキャンバスや検出メッセージの画像を取得する。`DEVICES_E2E_RECORDING_RECONNECT=1` を Android を含む構成に設定すると、録画中に ADB の接続を張り直す。ライブ映像に復帰し、録画停止ボタンが使えることを確認したうえで、保存した MP4 の動画トラックとフレームを検証する。保存した PNG、MOV、MP4 は構成別の `artifacts/media` に出力する。 [アプリの E2E](../e2e/desktop-app.e2e.ts)

本書の画面を撮影したデスクトップ E2E は、3 通りの端末構成、エージェント状態の自動反映、端末ごとの外観変更とホーム操作、解放後の表示を検証する。 [E2E ランナー](../scripts/test-e2e.sh) · [セッションの E2E](../e2e/group.e2e.ts) · [Android APK の E2E](../e2e/android-app.e2e.ts) · [E2E 運用](e2e-adoption.md) · [描画と操作の計測](multi-device-performance.md)
