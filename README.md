# Devices

iOS シミュレータと Android エミュレータを Mac から表示・操作します。CLI で端末を指定し、Mac アプリでセッションを開きます。

画面の状態と CLI の出力は [開発者向け仕様書](docs/developer-spec.md) を参照してください。コマンドの構文は `devices --help` で確認できます。

## 起動する

開発には Nix を使います。`./scripts/dev.sh` で Rust コンパイラ、Cargo、Rustfmt、Python が使えます。バージョンは `flake.lock` で固定します。`build-core.sh` は Nix の Cargo と Rust コンパイラを使い、Nix が取り込んだ依存ライブラリからオフラインでビルドします。

```sh
./scripts/dev.sh
./scripts/check-toolchain.sh
./scripts/build-app.sh
/usr/bin/xcrun swift build -c release --product devices
./scripts/run-app.sh
```

Android も操作する場合は `./scripts/dev.sh --android` で入り直します。Android SDK ライセンスに同意済みの環境で Android 用シェルを選択してください。`./scripts/check-toolchain.sh --android` は Nix の ADB、エミュレータと API 32 の ARM64 イメージを確認します。

Xcode 27（ビルド `27A266a`）と iOS 27.0 ランタイム（`24A434`）は Apple の配布物をホストに用意します。Xcode が既定の場所以外にある場合は `DEVELOPER_DIR` を指定します。`./scripts/check-toolchain.sh --ios` でランタイムのビルド番号を確認できます。

左の一覧からセッションを開き、中央の映像で端末を操作します。ミラーをクリックするとタップになります。macOS 15 以降では、別のウィンドウから戻った最初のクリックやドラッグも端末に送ります。ドラッグすると、押した位置から離した位置まで、移動中の座標も端末に送ります。

端末の右にある外観ボタンを押すと、端末のライトとダークが切り替わります。録画ボタンを押すと録画が始まり、同じ位置の停止ボタンを押すと保存先を選べます。保存形式は iOS が MOV、Android が MP4 です。Android の録画ツールに上限がある場合、上限に達した時点で保存先を選べます。

ドラッグ中は、iOS では SimulatorKit、Android ではエミュレータのローカルコンソールに座標を送ります。Android で画面サイズが上書きされている場合やコンソールが使えない場合は、接続を維持した ADB シェルを使います。どちらの OS でもライブ入力が使えない場合は、ボタンを離してからタップやスワイプを送ります。

iOS のミラーは画面同期を保ったまま、CoreSimulator の映像をフレーム単位で表示します。映像の形式が合わない場合や表示処理が追いつかない場合は、従来の Metal 描画を使います。タップとドラッグは映像上の位置を SimulatorKit に直接送ります。シミュレータの再起動を検知したら、次の操作の送信前に接続を更新します。ホーム、文字入力、要素の検索には、選択中の Xcode でビルドする XCTest 補助プロセスを使います。初回はビルドと起動を待ちます。CLI を移動するときは同じディレクトリに `Devices_DevicesCore.bundle` もコピーしてください。

`devices diagnose <device>` で、端末を操作せずに入力経路を確認できます。標準出力の JSON の `ready` が `false` なら終了コードは 1 です。GUI では端末右側の「入力の診断」で確認できます。アプリが実際に応答したかは操作後の表示を検証してください。[判定内容と制約](docs/architecture.md#入力の診断)

iOS 27.0 のプレビューでは、ロック画面の下端中央から上にスワイプすると、消灯中なら画面を点灯してから操作を送ります。解除後も消灯が続く場合は、表示中のセッションで一度だけ自動復旧を試みます。復旧では再ロック、点灯、上へのスワイプを行います。パスコードは入力しません。ロックしたままの端末や E2E 実行中のセッションには介入しません。

プレビューを開く前から停止していた場合などは「入力の診断」→「画面を復旧」を使えます。CLI では診断が `checks.unlocked: true` と `checks.screenAwake: false` を返すときに `devices session recover-display "$session_id"` を実行します。

Android Emulator 37.3.10（ビルド 16970787）のセッション専用端末では、縦向きのプレビューに画面更新を直接通知して、スワイプの反映を早めます。端末の起動時に、認証付きのローカル gRPC サーバーを有効にします。ほかのビルドや回転時は従来の映像経路を使います。[応答時間の計測結果](docs/performance.md#android-の操作応答)

Devices から起動した Android は、エミュレータの共有メモリから単体・ペアともに原寸の映像を受け取ります。共有メモリに対応していない場合や端末の表示サイズが一致しない場合は、ADB 経由で長辺を単体表示で最大 1280 px、ペア表示で最大 960 px に縮小します。PNG 保存には端末の解像度を使います。ライブ経路が失敗した場合はスクリーンショットを定期取得します。性能と再現手順は [単体表示の計測](docs/performance.md) と [4 台の計測](docs/multi-device-performance.md) を参照してください。

## CLI で端末を指定する

`devices list --json` で、Devices CLI から追加した端末の ID を確認します。iOS は `simulator:`、Android は `android:` から始まる ID を使います。Mac アプリのサイドバーに CLI で作成したセッションが自動で表示されます。各行の右側のアイコンで、割り当てた端末の種類を確認できます。

```sh
cli="$(/usr/bin/xcrun swift build -c release --show-bin-path)/devices"
"$cli" list --json
"$cli" session start feature-a "$ios_id" "$android_id"
```

セッション名は必須です。名前が `simulator:`、`android:`、`avd:` で始まる場合は、`session start --name` に続けて名前と端末 ID を渡します。

セッションに指定できるのは、iOS 1 台、Android 1 台、または iOS と Android を 1 台ずつです。実際の端末 ID は `session start` が返す `members` で確認してください。

**iOS の端末を増やさずに使う場合**は `devices session start feature-a simulator:auto` を実行します。割り当てのない管理端末から、起動済み、起動中、停止中の順に 1 台選びます。全台が使用中なら新規作成せずにエラーを返します。`--slim` とは併用できません。前のアプリやデータは残るため、特定の環境が必要な場合は端末 ID を指定してください。

使用中の端末 ID を明示して別セッションを開始すると、iOS は同じ機種・OS の初期状態のシミュレータ、Android は同じ AVD の別インスタンスを用意します。iOS の新規端末はセッション終了後も残ります。空き枠がない場合はエラーになります。

iOS 27.0（`24A434`）でこの競合のために新規作成した端末では、壁紙ギャラリーの定期的な再描画を抑えます。サービスは停止しません。既存端末の割り当て、`simulator:auto`、事前起動には適用しません。壁紙の選択や更新を検証する場合は、空いている既存端末か `--slim --keep wallpaper` を使ってください。

`session start` は起動要求後に戻ります。`slim.wallpaperSetupPending` が `true` なら設定待ちです。`session wait` で完了を待つと、適用時は `slim.reducesWallpaperWork` が `true`、`slim.unloaded` が空配列になります。`session close` はこの専用端末を停止し、追加した設定を戻します。端末自体は残ります。

キャンバスには、そのセッションに割り当てられた端末だけが表示されます。iOS と Android を1台ずつ指定すると、iOS が左、Android が右に並びます。ホームへの移動や外観の切り替えには、各端末の横にあるボタンを使います。

### 停止中の iOS を先に起動する

ビルドなどを待つ間に iOS を起動できます。利用予定の約 10 秒前に予約し、実際に使うときに同じセッション ID で `wait` を実行します。

```sh
session_id=$("$cli" session preboot --timeout 30 feature-a simulator:auto | jq -er .id)
# ここで端末を使わない準備を進める
"$cli" session wait "$session_id"
```

予約対象は、どのセッションにも割り当てられていない停止中の管理端末 1 台です。`simulator:auto` を省略するか、`simulator:UDID` で指定できます。空きがなければ失敗します。端末の追加、アプリの削除、壁紙設定の変更は行いません。

端末にインストール済みのアプリも先に開くには、`--launch` にバンドル ID を渡します。対象のアプリが入っている端末を指定してください。[検証環境](docs/performance.md#10-秒前の予約でアプリの起動待ちが残る理由)では、予約から約 10 秒でアプリの起動コマンドが完了しました。利用要求と重なると、端末だけを予約した場合より待ち時間が増えることがあります。準備が終わったら時間を空けずに `wait` を呼んでください。

```sh
session_id=$("$cli" session preboot --launch com.example.app feature-a "simulator:$udid" | jq -er .id)
# ほかの準備を進める
"$cli" session wait "$session_id"
```

`--launch` を指定すると、入力診断に成功した時点でアプリを自動で開きます。`wait` の前でも通信やデータ更新が始まることがあり、キャンセルしてもアプリの処理は巻き戻せません。ビルド後にアプリを入れ替える場合は指定を省き、インストール後に起動してください。`wait` は起動コマンドの成功まで待ちます。最初の画面の描画や操作対象の出現は、フロー側で確認してください。

- 利用を取りやめる場合は `"$cli" session cancel "$session_id"` で停止します。予約中の `release`、`close`、`wait` の中断でも停止します。
- 予約から既定で 30 秒（指定範囲 1〜60 秒）以内に `wait` が成功しなければ、自動で停止して割り当てを解除します。起動と入力診断の時間も含みます。
- アプリの起動コマンドは最長 10 秒、予約の残り時間が短い場合はその時間まで待ちます。起動失敗時は `wait` でエラーを返し、予約を解除して端末を停止します。`wait` を呼ばなければ予約期限に自動停止します。
- `wait` が成功するとキャンバスに表示され、通常と同じく 5 分間確保されます。以降は予約の期限や `cancel` で停止しません。作業後は `session close` で割り当てを解除してください。起動したまま再利用できます。

## 操作フローを設計する

Codex のプラグイン一覧で **Devices** をソースに選び、**Devices Design** をインストールします。CLI から設定する場合は、プロジェクトのルートで実行します。

```sh
codex plugin marketplace add .
codex plugin add devices-design@devices-local
```

新しい Codex セッションで `$devices-design:design` に設計したい操作を続けます。たとえば「`$devices-design:design` 並んだ端末の起動状況を見分けられる表示を設計して」と依頼できます。個別の工程から始める場合は、`$devices-design:design-compare` や `$devices-design:design-validate` を指定します。 [設計の入口](plugins/devices-design/skills/design/SKILL.md) · [pstack の調査と設計判断](docs/devices-design-rationale.md)

## CLI で操作する

```sh
./scripts/build-core.sh
/usr/bin/xcrun swift build -c release --product devices
cli="$(/usr/bin/xcrun swift build -c release --show-bin-path)/devices"
"$cli" list --json
```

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

Rust と描画の境界は [端末グループの構成](docs/architecture.md) を参照してください。

### エージェント用の端末を確保する

最初に `devices capacity` と `devices list` で空き枠と再利用できる端末を確認します。新たに追加する場合は `devices add --help` で iOS、Android、両方の構文を確認してください。`add` は起動完了まで待ち、端末 ID を JSON で返します。iOS の端末タイプとランタイム ID は `xcrun simctl list devicetypes` と `xcrun simctl list runtimes`、Android のテンプレート名は `devices avds` で確認できます。Xcode や Android Studio で追加した端末や以前のセッションは、Devices に自動で取り込みません。

`devices session start` に `simulator:auto`、`devices list` の端末 ID、または `avd:テンプレート名@ポート` を渡します。前のセッションが完了したら `session close` で割り当てを解除すると、次のセッションでそのまま起動済みの iOS 端末を再利用できます。

以下は `./scripts/dev.sh --e2e` で入ったシェルで実行します。Android テンプレート名は `devices avds` で確認できます。

```sh
"$cli" session start feature-a simulator:auto avd:Pixel_API_32@5558
"$cli" session wait "$session_id"
"$cli" session e2e "$session_id" -- sh -c \
  './scripts/test-e2e.sh --android-app "$DEVICES_ANDROID_ID" ./app.apk com.example.app ./scenario.json'
```

`session start` が返す JSON の `id` を `session_id` に設定します。`session wait` が全台の起動を確認します。`session e2e` の実行中はキャンバスの右上に **E2E 実行中** と表示され、終了後も同じセッションでライブ画面を開けます。手動で操作を続ける場合は `session renew` で確保期限を 5 分延長し、作業後は `session release` を実行します。解放後や期限切れの後も、起動している端末のライブ画面を同じセッションで開けます。

端末の割り当ては `session release` や期限切れの後も続きます。作業が完了して端末を次のセッションで再利用するときは `devices session close "$session_id"` を実行します。セッションは一覧から消えます。既存端末は起動したままです。セッション専用の Android は停止して作業コピーを破棄します。軽量起動した専用の iOS 端末は停止してデータを残します。

E2E の実行には次のコマンドを使います。対象セッションで進行中の手動操作が終わるのを待ち、テスト中はプレビューのタッチを遮断し、端末右側の操作ボタンを隠します。実行中も画面を確認できます。ほかのセッションは操作できます。終了・失敗・中断時に解除します。通常の `session exec` ではこの制御は入りません。

```sh
"$cli" session wait "$session_id"
"$cli" session e2e "$session_id" -- ./node_modules/.bin/e2e run
```

テストコマンドはプロジェクトで用意します。対象の選択には下記の環境変数を使います。両 OS でステップをそろえる場合は、双方の要素が見つかるまでフロー内で待ち、操作後の結果を OS ごとに検証します。外部の Simulator ウィンドウや直接の ADB 操作は制御対象外です。

`session exec` と `session e2e` 内の `devices list` と端末操作は、そのセッションの端末に限定されます。子プロセスには `DEVICES_SESSION_ID` と、割り当てに応じて `DEVICES_IOS_ID`、`DEVICES_ANDROID_ID`、`ANDROID_SERIAL` が渡ります。

### iOS のセッションで一部のサービスを停止する（実験的機能）

起動中のメモリ使用量を抑えたい場合は、テストに必要な機能を確認してから `--slim` を指定してください。サービスの停止は `--slim` を指定した場合に限ります。

iOS 27.0 で `--slim` を指定すると、指定端末の機種と OS を使って専用のシミュレータを 1 台新規作成します。元の端末やアプリのデータはコピーしません。**新規作成のたびに空き枠が 1 台分必要です。** 終了後も専用端末は残り、上限に含まれます。

```sh
"$cli" session start --slim --keep health,weather feature-a "$ios_id"
```

この例ではヘルスケアと天気を残します。`--keep` で `siri`、`spotlight`、`health`、`home`（ホームアプリ）、`weather`、`news` を指定できます。指定しなかったグループのサービスは、その起動中だけ停止します。Push、StoreKit、Universal Links、iCloud、ウィジェット、PosterBoard は登録を確認します。配信や課金など、アプリ固有の動作は別途テストしてください。

iOS 27.0 のビルド `24A434` では、専用端末の壁紙ギャラリーの事前描画と更新も抑えます。**壁紙の選択や変更をテストするときは `--keep wallpaper` を指定してください。** ほかのグループとも組み合わせられます。

```sh
"$cli" session start --slim --keep wallpaper,health,weather feature-b "$ios_id"
```

`session start --slim` は起動と設定の確認が終わるまで待ちます。`slim.simulatorID` は専用端末、`slim.unloaded` は停止したサービスです。`slim.reducesWallpaperWork` が `true` の場合、専用端末に壁紙の設定を追加します。対応外のビルドや既存の設定がある場合は追加しません。

**作業後は `devices session close "$session_id"` を実行してください。** `session release` や端末の再起動だけでは、追加した壁紙設定が残ります。`close` は専用端末を停止し、追加した設定を削除します。手動で停止済みでも `close` が必要です。[計測結果と制約](docs/performance.md#ios-シミュレータの軽量起動)も確認してください。

### Android のセッション専用スナップショット

停止中の AVD を `avd:テンプレート名@ポート` で指定すると、セッション専用のコピーから起動します。元の AVD に保存済みのアプリやアカウントはすべてのコピーに含まれるので、検証用のテンプレートを使ってください。同じポートが別のセッションや管理中の端末に割り当てられている場合は、空きポートを選びます。

```sh
"$cli" session start --full-hd feature-a avd:Pixel_API_32@5558
"$cli" session wait "$session_id"
"$cli" session close "$session_id"
```

`session_id` には `start` の結果の `id` を使います。通常は保存済みの Quick Boot を使い、スナップショットがなければコールド起動します。`--full-hd` では保存した画面設定が 1080 × 1920、480 dpi の場合だけ復元を試みます。復元後の動作に問題があれば、セッションを閉じてから `session start --cold` で起動し直せます。

`release` 後もアプリの操作やインストールを続けられます。`close` で専用コピー内の変更は失われます。元の AVD やほかのセッションには書き戻しません。[計測結果](docs/performance.md#android-のセッション専用スナップショット)

すでに起動した端末を使う場合は `android:emulator-5558` のように ID を指定します。未割り当ての端末はそのまま使い、別セッションが使用中なら元の AVD から専用コピーを作ります。`devices add android --full-hd` は従来どおりコールド起動です。

独立した iOS データが必要なときは、`devices add ios --name <name> --clone <simulator>` で停止中の管理対象を複製し、返された ID を使います。終了後も不要な端末は `devices shutdown <device>` で停止できます。起動直後に CLI を戻す場合は `devices boot <simulator> --no-wait` を使います。

アプリ削除直後に iOS シミュレータを停止すると、次回起動時にアプリ一覧の再取得で時間がかかることがあります。Devices は削除の登録処理が残っている場合だけ、停止前に最長 10 秒待ちます。処理の状態を読み取れない場合や時間切れの場合も停止を続行します。

### 端末の上限を設定する

`devices capacity` で Devices が管理する端末の使用数、上限、追加できる台数を確認できます。既定の上限は iOS の登録済みシミュレータ 4 台と、Android の同時起動 2 台です。上限に達すると iOS の作成・複製または新しい AVD インスタンスの起動を拒否します。管理中の iOS の起動や、起動済み Android の再利用は引き続きできます。

変更する場合は `~/Library/Application Support/Devices/Capacity.json` を作成し、次のように指定します。`0` でその種類の追加を止められます。

```json
{
  "iosSimulators": 4,
  "androidInstances": 2
}
```

iOS は停止中も 1 台として数え、Xcode から端末を削除すると枠が空きます。Android は停止するとその枠が空きます。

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

macOS ウィンドウとキャンバスを検証する場合は `--desktop --paired` を使います。4 台指定の既定の構文に `--desktop` を付けると、iOS と Android を引数の各順番で 1 台ずつ組にして並列に検証します。`--desktop --doctor` で実行元アプリの権限を確認できます。画面収録を許可している場合、`DEVICES_E2E_SCREENSHOT=1` を指定すると成功時のキャンバスも保存します。 [e2e の運用](docs/e2e-adoption.md)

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

保存先には新しいファイル名を指定します。録画はセッションの全端末を含み、GUI を開かずに実行できます。失敗時に端末別の動画も残すには `DEVICES_DEVICE_VIDEO=1` を指定します。[フローの書き方と計測結果](flows/README.md)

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

セッションの自動反映、ライブ画面の入力、端末別の操作、PNG の保存とキャンセル、動画の保存、解放後の表示を確認します。`diagnostics` は端末の引数を取らず、ADB を検出できない場合の詳細表示を確認します。操作テストは macOS のポインタとキーボードを使うため、実行中は Devices を前面に保ちます。各構成の PNG、動画、検証結果は `.build/e2e-run.*/<構成>/artifacts` に保存します。 [E2E の運用](docs/e2e-adoption.md)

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
