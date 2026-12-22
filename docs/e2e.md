# E2E の実行

## セッションで E2E を実行する

以下は `./scripts/dev.sh --e2e` で入ったシェルで実行します。Android テンプレート名は `devices avds` で確認できます。

```sh
session_id=$("$cli" session start feature-a simulator:auto avd:Pixel_API_32@5558 | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
"$cli" session wait "$session_id"
"$cli" session e2e "$session_id" -- sh -c \
  './scripts/test-e2e.sh --android-app "$DEVICES_ANDROID_ID" ./app.apk com.example.app ./scenario.json'
```

`session wait` が全台の起動を確認します。`session e2e` の実行中はキャンバスの右上に **E2E 実行中** と表示され、終了後も同じセッションでライブ画面を開けます。解放後や期限切れの後も、起動している端末のライブ画面を同じセッションで開けます。

端末の確保と終了の扱いは [セッションの管理](sessions.md#確保と終了) を参照してください。

E2E の実行には次のコマンドを使います。対象セッションで進行中の手動操作が終わるのを待ち、テスト中はプレビューのタッチを遮断し、端末右側の操作ボタンを隠します。実行中も画面を確認できます。ほかのセッションは操作できます。終了・失敗・中断時に解除します。通常の `session exec` ではこの制御は入りません。

```sh
"$cli" session wait "$session_id"
"$cli" session e2e "$session_id" -- ./node_modules/.bin/e2e run
```

テストコマンドはプロジェクトで用意します。対象の選択には下記の環境変数を使います。両 OS でステップをそろえる場合は、双方の要素が見つかるまでフロー内で待ち、操作後の結果を OS ごとに検証します。外部の Simulator ウィンドウや直接の ADB 操作は制御対象外です。

`session exec` と `session e2e` 内の `devices list` と端末操作は、そのセッションの端末に限定されます。子プロセスには `DEVICES_SESSION_ID` と、割り当てに応じて `DEVICES_IOS_ID`、`DEVICES_ANDROID_ID`、`ANDROID_SERIAL` が渡ります。

## 端末操作の E2E を実行する

E2E は端末を操作する前に、隔離した設定を使って CLI の端末上限と管理対象の扱いを確認します。ビルド済みの CLI を使うと、この確認だけを端末なしで実行できます。

```sh
python3 scripts/test-cli-contract.py "$cli"
```

Devices CLI で検証用の iOS シミュレータと Android エミュレータを各 2 台起動します。`devices list` の端末 ID をそのまま指定します。iOS は `simulator:<UUID>`、Android は `android:emulator-<ポート>` です。E2E はプラットフォーム別に並列で実行し、端末の検出、外観変更、設定アプリからホームへの復帰を検証します。

```sh
./scripts/dev.sh --e2e ./scripts/test-e2e.sh "$ios_id_1" "$ios_id_2" "$android_id_1" "$android_id_2"
./scripts/dev.sh --e2e ./scripts/test-e2e.sh --four-device "$ios_id_1" "$ios_id_2" "$android_id_1" "$android_id_2"
```

`--four-device` は 4 台を一つの `devices batch` で操作し、全台のコマンド実行区間が重なったことも検証します。実行結果と端末別のコマンド時刻は `.build/e2e-run.*/ios/artifacts`、`android/artifacts`、または `mixed/artifacts` に出力されます。

macOS ウィンドウとキャンバスを検証する場合は `--desktop --paired` を使います。4 台指定の既定の構文に `--desktop` を付けると、iOS と Android を引数の各順番で 1 台ずつ組にして並列に検証します。`--desktop --doctor` で実行元アプリの権限を確認できます。画面収録を許可している場合、`DEVICES_E2E_SCREENSHOT=1` を指定すると成功時のキャンバスも保存します。 [e2e の運用](e2e-adoption.md)

### 同じステップを両 OS で実行してキャンバスを録画する

起動済みの検証用セッションで、初回にサンプルアプリをインストールします。Node.js 24、Xcode、Android 用には JDK と Android SDK を使います。片方の OS だけを割り当てた場合は、その端末だけで実行できます。

```sh
cli="$PWD/.build/release/devices"
npm --prefix flows ci --ignore-scripts
"$cli" session wait "$session_id"
"$cli" session e2e "$session_id" -- ./flows/prepare.sh ./flows/fixture/install.sh
DEVICES_TAP_CLI="$cli" DEVICES_ROUNDS=5 "$cli" session e2e "$session_id" \
  --record "$PWD/.build/canvas.mp4" -- npm --prefix flows run flow -- advance.e2e.ts
# 2 台でサンプルを 5 周した場合
xcrun swift scripts/measure-canvas.swift .build/canvas.mp4 5
```

`prepare.sh` はアプリのビルド・インストールと並行して、割り当てられた iOS の自動操作ランナーを起動します。Android のみの場合は指定コマンドだけを実行します。準備が成功したら同じセッションのまま録画とテストを開始してください。アプリに変更がなく、インストール済みなら次回は準備を省略できます。

保存先には新しいファイル名を指定します。録画はセッションの全端末を含み、GUI を開かずに実行できます。失敗時に端末別の動画も残すには `DEVICES_DEVICE_VIDEO=1` を指定します。[フローの書き方と計測結果](../flows/README.md)

### iOS と Android のセットで E2E を実行する

`--paired` には iOS と Android の端末 ID を交互に渡します。1 組から実行でき、複数組を指定するとセットごとに別の E2E プロセスが並行して動きます。端末の重複指定はエラーになります。

```sh
./scripts/dev.sh --e2e ./scripts/test-e2e.sh --paired \
  "$ios_id_1" "$android_id_1" "$ios_id_2" "$android_id_2"
./scripts/dev.sh --e2e ./scripts/test-e2e.sh --desktop --paired "$ios_id_1" "$android_id_1"
```

端末別の結果は `.build/e2e-run.*/pair-1/artifacts`、`pair-2/artifacts` などに保存します。1セットだけの場合は `pair/artifacts` に保存します。デスクトップのテストは CLI で端末を割り当て、各セッションで指定した端末だけのライブ映像が見えることを確認します。

### Devices アプリの操作と保存を E2E で確認する

再利用できる端末がなければ、`devices add both` で iOS と Android を 1 台ずつ追加します。`./scripts/dev.sh --e2e` で入ったシェルでは、返された `simulator:…` と `android:…` の ID をそのまま E2E に渡せます。`--avd` は `devices avds` に表示されたテンプレート名に置き換えてください。

```sh
pair=$("$cli" add both --name 'E2E iPhone' --device-type 'iPhone 17 Pro' \
  --runtime com.apple.CoreSimulator.SimRuntime.iOS-27-0 --avd Pixel_API_32 --port 5558) || exit $?
ios_id=$(printf '%s' "$pair" | python3 -c 'import json, sys; print(json.load(sys.stdin)["ios"])')
android_id=$(printf '%s' "$pair" | python3 -c 'import json, sys; print(json.load(sys.stdin)["android"])')
./scripts/test-e2e.sh --desktop-app paired "$ios_id" "$android_id"
```

`paired` は 1 台ずつを同じキャンバスに配置します。`all` は iOS 単体、Android 単体、ペアの順に、それぞれ空のセッション一覧から検証します。各構成は個別にも実行できます。

```sh
./scripts/dev.sh --e2e ./scripts/test-e2e.sh --desktop-app ios "$ios_id"
./scripts/dev.sh --e2e ./scripts/test-e2e.sh --desktop-app android "$android_id"
./scripts/dev.sh --e2e ./scripts/test-e2e.sh --desktop-app paired "$ios_id" "$android_id"
./scripts/dev.sh --e2e ./scripts/test-e2e.sh --desktop-app all "$ios_id" "$android_id"
./scripts/dev.sh --e2e ./scripts/test-e2e.sh --desktop-app diagnostics
```

セッションの自動反映、ライブ画面の入力、端末別の操作、PNG の保存とキャンセル、動画の保存、解放後の表示を確認します。`diagnostics` は端末の引数を取らず、ADB を検出できない場合の詳細表示を確認します。操作テストは macOS のポインタとキーボードを使うため、実行中は Devices を前面に保ちます。各構成の PNG、動画、検証結果は `.build/e2e-run.*/<構成>/artifacts` に保存します。 [E2E の運用](e2e-adoption.md)

### 開発中の Android アプリを E2E で確認する

ビルド済み APK、`devices add android` で起動したエミュレータの ID、アプリのパッケージ名、シナリオを指定します。`e2e` は `devices` CLI を呼び出してインストール、起動、画面の読み取り、タップ、PNG 保存を行います。開発ごとに別のエミュレータを割り当てれば、APK ができた順にそれぞれ実行できます。

```sh
./scripts/dev.sh --e2e ./scripts/test-e2e.sh --android-app \
  android:emulator-5558 ./app.apk com.example.app ./scenario.json
```

`initial` に起動後の画面テキスト、`tap` にコントロールのテキストまたはアクセシビリティラベル、`expect` にタップ後の画面テキストを指定します。テキストは完全一致で確認します。

```json
{
  "initial": "Ready",
  "steps": [{ "tap": "Continue", "expect": "Complete" }]
}
```

報告書 `report.json`、APK の SHA-256 とインストール時刻を記した `install.json`、最後の画面 `final-screen.png` は、実行時に表示される `artifacts` ディレクトリに保存されます。
`report.json` には、撮影に成功した試行ごとに最後の画面のパスを記録します。CLI で撮影した PNG は加工せず保存するため、レポートでは `download`（`image/png`）として扱います。

異なる APK の並列検証を再現するには、起動済みの新規テスト用 AVD を 2 台用意して次を実行します。スクリプトは A のインストール完了を待って B をビルドし、両方のインストールが済んだ後も E2E の実行区間が重なったことを確認します。

```sh
./scripts/dev.sh --e2e ./scripts/prove-android-app-e2e.sh android:emulator-5558 android:emulator-5560
```
