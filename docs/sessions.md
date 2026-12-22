# 端末とセッション

## 確保と終了

通常のセッションは 5 分間確保され、`session renew` で 5 分延長できます。`session release` または期限切れでは確保が終わりますが、セッションと端末の割り当ては残ります。起動中の端末はライブ画面で引き続き操作できます。Android は条件を満たすと[自動一時停止](#android-の自動一時停止)しますが、Devices の操作で再開できます。作業が終わったら `session close "$session_id"` でセッションを閉じ、一覧から消して割り当てを解除します。実行中のエージェントコマンドがある場合は終了を待ってください。

| 端末 | release・期限切れ | close 成功後の端末とデータ | 上限の枠 |
| --- | --- | --- | --- |
| 既存 iOS | 端末とデータはそのまま | 起動したまま、データは残る | 登録中は使用中 |
| 既存 Android | データはそのまま。自動一時停止する場合がある | 一時停止中なら再開し、起動したままデータは残る | 起動中は使用中 |
| 専用 Android | コピー内のデータはそのまま。自動一時停止する場合がある | 停止し、コピーとその変更を破棄。元の AVD は残る | 停止後に空く |
| 競合で作った iOS | 端末とデータはそのまま | 壁紙の設定を管理する端末は停止し設定を戻す。それ以外は起動したまま。端末とデータは残る | 登録中は使用中 |
| slim の iOS | 端末とデータはそのまま | 停止し、追加した壁紙設定を戻す。端末とデータは残る | 登録中は使用中 |

いずれも `close` で割り当てを解除します。停止や復元に失敗した場合はセッションを閉じず、再試行できます。事前起動の予約中は例外で、`release` や `close` も予約を取り消して端末を停止します。[予約の期限](#停止中の-ios-を先に起動する)を確認してください。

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

`session start` は起動要求後に戻ります。`slim.wallpaperSetupPending` が `true` なら設定待ちです。`session wait` で完了を待つと、適用時は `slim.reducesWallpaperWork` が `true`、`slim.unloaded` が空配列になります。終了時の扱いは [確保と終了](#確保と終了) を参照してください。

キャンバスには、そのセッションに割り当てられた端末だけが表示されます。iOS と Android を1台ずつ指定すると、iOS が左、Android が右に並びます。ホームへの移動や外観の切り替えには、各端末の横にあるボタンを使います。

### 停止中の iOS を先に起動する

ビルドなどを待つ間に iOS を起動できます。利用予定の約 10 秒前に予約し、実際に使うときに同じセッション ID で `wait` を実行します。

```sh
session_id=$("$cli" session preboot --timeout 30 feature-a simulator:auto | jq -er .id)
# ここで端末を使わない準備を進める
"$cli" session wait "$session_id"
```

予約対象は、どのセッションにも割り当てられていない停止中の管理端末 1 台です。`simulator:auto` を省略するか、`simulator:UDID` で指定できます。空きがなければ失敗します。端末の追加、アプリの削除、壁紙設定の変更は行いません。

端末にインストール済みのアプリも先に開くには、`--launch` にバンドル ID を渡します。対象のアプリが入っている端末を指定してください。[計測結果](performance.md#10-秒前の予約でアプリの起動待ちが残る理由)を参照してください。利用要求と重なると、端末だけを予約した場合より待ち時間が増えることがあります。準備が終わったら時間を空けずに `wait` を呼んでください。

```sh
session_id=$("$cli" session preboot --launch com.example.app feature-a "simulator:$udid" | jq -er .id)
# ほかの準備を進める
"$cli" session wait "$session_id"
```

`--launch` を指定すると、入力診断に成功した時点でアプリを自動で開きます。`wait` の前でも通信やデータ更新が始まることがあり、キャンセルしてもアプリの処理は巻き戻せません。ビルド後にアプリを入れ替える場合は指定を省き、インストール後に起動してください。`wait` は起動コマンドの成功まで待ちます。最初の画面の描画や操作対象の出現は、フロー側で確認してください。

- 利用を取りやめる場合は `"$cli" session cancel "$session_id"` で停止します。予約中の `release`、`close`、`wait` の中断でも停止します。
- 予約から既定で 30 秒（指定範囲 1〜60 秒）以内に `wait` が成功しなければ、自動で停止して割り当てを解除します。起動と入力診断の時間も含みます。
- アプリの起動コマンドは最長 10 秒、予約の残り時間が短い場合はその時間まで待ちます。起動失敗時は `wait` でエラーを返し、予約を解除して端末を停止します。`wait` を呼ばなければ予約期限に自動停止します。
- `wait` が成功するとキャンバスに表示され、通常と同じく 5 分間確保されます。以降は予約の期限や `cancel` で停止しません。以降の終了方法は [確保と終了](#確保と終了) を参照してください。

### エージェント用の端末を確保する

最初に `devices capacity` と `devices list` で空き枠と再利用できる端末を確認します。新たに追加する場合は `devices add --help` で iOS、Android、両方の構文を確認してください。`add` は起動完了まで待ち、端末 ID を JSON で返します。iOS の端末タイプとランタイム ID は `xcrun simctl list devicetypes` と `xcrun simctl list runtimes`、Android のテンプレート名は `devices avds` で確認できます。Xcode や Android Studio で追加した端末や以前のセッションは、Devices に自動で取り込みません。

`devices session start` に `simulator:auto`、`devices list` の端末 ID、または `avd:テンプレート名@ポート` を渡します。[確保と終了](#確保と終了) を確認してください。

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

**作業後は `devices session close "$session_id"` を実行してください。** `session release` や端末の再起動だけでは、追加した壁紙設定が残ります。`close` は専用端末を停止し、追加した設定を削除します。手動で停止済みでも `close` が必要です。[計測結果と制約](performance.md#ios-シミュレータの軽量起動)も確認してください。

### Android のセッション専用スナップショット

停止中の AVD を準備しておくと、セッション開始時にその Quick Boot ベースから専用コピーを復元できます。元の AVD は変更しません。**準備時のアプリやログイン状態もコピーされる**ため、検証用のテンプレートを使ってください。準備中は Android の空き枠が 1 台分必要です。

```sh
"$cli" avds prepare Pixel_API_32
"$cli" avds status Pixel_API_32 --json
```

Full HD 用には `"$cli" avds prepare Pixel_API_32 --full-hd` を実行します。通常解像度と Full HD のベースは別々で、`status` は両方の状態を返します。準備は M3 Max での 1 回の計測で約 100 秒、ベース 1 つにつき約 3 GB のディスクを使いました。作り直しても古いベースは自動削除されず、残った世代のパスと割当サイズの合計が標準エラーに表示されます。

Emulator、システムイメージ、元 AVD の設定が変わるとベースは失効します。`status` が `stale` や `invalid` を返したら、元の AVD を停止し、同じ `prepare` コマンドを再実行してください。元 AVD のアプリやログイン状態を更新した場合も、その変更を取り込むには作り直します。[準備と判定の詳細](architecture.md#android-セッションの分離)

準備後、AVD 名と空きポートを指定して開始します。同じポートが別のセッションや管理中の端末に割り当てられている場合は、空きポートを選びます。**`close` は専用コピー内の変更を破棄します。** 元の AVD やほかのセッションには書き戻しません。

```sh
session_id=$("$cli" session start feature-a avd:Pixel_API_32@5558 | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
"$cli" session wait "$session_id"
"$cli" session close "$session_id"
```

準備済みベースがない場合は元 AVD にある互換スナップショットも使用できます。互換スナップショットがない、失効したベースがあるなど復元できない場合は、理由を標準エラーと `androidBoot` に出してコールド起動します。復元を確認できない場合も理由を表示します。`--require-restore` は復元を確認できなければ失敗し、`--cold` とは併用できません。Full HD は `--full-hd` を指定し、1080 × 1920、480 dpi のスナップショットを復元します。復元後に問題があればセッションを閉じ、`session start --cold` で起動し直してください。[計測結果](performance.md#android-のセッション専用スナップショット)

すでに起動した端末を使う場合は `android:emulator-5558` のように ID を指定します。未割り当ての端末はそのまま使い、別セッションが使用中なら元の AVD から専用コピーを作ります。`devices add android --full-hd` は従来どおりコールド起動です。

独立した iOS データが必要なときは、`devices add ios --name <name> --clone <simulator>` で停止中の管理対象を複製し、返された ID を使います。終了後も不要な端末は `devices shutdown <device>` で停止できます。起動直後に CLI を戻す場合は `devices boot <simulator> --no-wait` を使います。

アプリ削除直後に iOS シミュレータを停止すると、次回起動時にアプリ一覧の再取得で時間がかかることがあります。Devices は削除の登録処理が残っている場合だけ、停止前に最長 10 秒待ちます。処理の状態を読み取れない場合や時間切れの場合も停止を続行します。

### Android の自動一時停止

Mac アプリと CLI は同じ版を使ってください。古いアプリは画面の表示中を伝えられず、見ている端末が一時停止することがあります。

自動一時停止は既定で有効です。対象は開いているセッションに割り当てた、Devices 管理下の Android エミュレータです。既存端末もセッション専用端末も対象で、iOS やセッションに割り当てていない端末は対象外です。端末が非表示で、確保期限切れまたは `release` 済みで、実行中の操作がない場合に一時停止します。確保の終了と最後の操作・表示のうち遅い方から 60 秒待ちます。一時停止は CPU 使用を減らしますが、メモリ使用量は減りません。

Devices で画面を開くか操作すると再開します。CLI の `resume` でも再開でき、確保期限を延長します。一時停止中は `devices list --json` の `state` が `Paused`、`isReady` が `false` です。

```sh
"$cli" resume "$android_id"
```

**一時停止中の `adb shell` は応答を返しません。** 外部の adb や Android Studio を使う前に上記の `resume` を実行してください。外部ツールを使い続ける間は、セッションの自動一時停止を無効にします。`on` で再び有効にできます。

```sh
"$cli" session auto-pause "$session_id" off
"$cli" session auto-pause "$session_id" on
```

[動作の詳細](architecture.md#android-セッションの自動一時停止)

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
