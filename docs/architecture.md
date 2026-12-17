# 端末グループの構成

CLI と SwiftUI は [DevicesCore](../Sources/DevicesCore/Devices.swift) を共有します。Swift 側でセッションの確保とネイティブ API のライフサイクルを扱い、[Rust Core](../Rust/DevicesCore/src/lib.rs) に端末の検出と外部コマンドの実行を渡します。[DeviceBatch](../Sources/DevicesCore/DeviceBatch.swift) が端末を照合し、別端末の操作を並列実行します。同一プロセス内では同じ端末のバッチ操作を直列化します。制御は C ABI 経由で、ライブ映像は [iOS の IOSurface とビデオレイヤー、Android の共有メモリと CALayer](../Sources/DevicesApp/SurfaceCanvas.swift) で処理します。ライブ映像を制御リクエストから分離すると、端末の操作にフレームの転送を伴いません。

## 操作と端末の照合

Android は同じポートを別の AVD が再利用できます。ポートから得た ID と AVD 名を照合し、前の端末に対する操作やプレビューを別の端末に引き継がないようにします。準備済みの操作と実行結果を型にする方針は [Decision Contract Architecture](https://github.com/9uiLe/decision-cntract-architecture) に沿っています。実行後に失敗した操作は端末の状態を変えている場合があるため、自動再送しません。 [照合と実行](../Rust/DevicesCore/src/lib.rs)

## iOS のライブ映像

CoreSimulator は同じ IOSurface を更新します。[SimulatorFramePool](../Sources/DevicesVideo/SimulatorFramePool.swift) は描画用に BGRA 画像を原寸でコピーし、読み取り前後の更新番号が異なる場合は一度読み直します。画面サイズが変わるとフレームのプールを作り直します。プールは端末のプレビューごとに最大 5 枚で、描画待ちの画像は最新の 1 枚です。

[SurfaceCanvas](../Sources/DevicesApp/SurfaceCanvas.swift) は AVSampleBufferDisplayLayer に再生時刻待ちを省くよう指定します。タッチの開始・終了で画面同期を切り替えません。非対応形式、コピー失敗、ビデオレイヤーの混雑時には従来の Metal 描画を使います。[画面合成までの計測](performance.md#ios-の画面同期を維持した操作応答)も参照してください。

## Android のライブ映像

セッション専用 AVD の起動時に、検証済みの Android Emulator 37.3.10（ビルド 16970787）だけで `-grpc-use-token -grpc 0` を有効にします。旧版では [Apple Silicon で MMAP 配信中に異常終了する報告](https://issuetracker.google.com/issues/537802959) があります。

標準の縦向きでは [AndroidVideoEndpoint](../Sources/DevicesCore/AndroidVideoEndpoint.swift) が管理台帳と起動情報のプロセス、起動時刻、AVD 名、ポート、ビルドを照合します。接続先は `127.0.0.1` に限定し、プロキシとリダイレクトを無効にします。接続を受け付けたプロセスを確認してから認証トークンを送ります。

[AndroidScreenStream](../Sources/DevicesVideo/AndroidScreenStream.swift) は `streamScreenshot` で画面の更新通知を受け取り、専用の共有領域から原寸の RGBA 画像を読み取ります。ファイルは所有者だけが読み書きでき、最初の通知でファイル名を削除します。描画待ちは最新の 1 枚に制限します。接続できない場合、最初の画像を約 2 秒待っても届かない場合、配信が終了した場合、画像の形式や寸法が合わない場合は次の経路を使います。

エミュレータが `-share-vid` をサポートしていれば、[共有メモリの読み取り処理](../Sources/DevicesVideo/AndroidSharedVideo.swift) がポートに対応する領域を読み取り専用で開きます。端末の起動時刻より古いフレームや表示寸法と合わない領域は使いません。フレーム番号が変わったときだけ BGRA 画像をコピーし、画面の回転を反映します。コピー中に番号が変わった場合は次の画像を待ちます。描画待ちの画像は最新の 1 枚までです。

共有メモリが利用できない場合は従来の ADB 転送を使います。タッチ座標はすべての経路で Android の表示サイズを基準にします。

## 入力の診断

[診断](../Sources/DevicesCore/InputDiagnostics.swift) はユーザーの画面に入力せずに実行します。`session wait` もこの判定を使います。診断用の外部コマンドには 5 秒の期限を設け、時間切れになったプロセスを終了して回収します。端末一覧の取得は別です。

- iOS は起動状態、SpringBoard と backboardd の実行、SimulatorKit の HID 接続を確認します。iOS 27.0 では SpringBoard の `lockstate`、`lockcomplete`、`hasBlankedScreen` も確認します。ロック中、遷移中、消灯中は準備完了にしません。
- Android は起動完了、InputDispatcher の有効化、配信停止の解除、メインディスプレイのフォーカスを確認します。判別できない出力は成功扱いにしません。

いずれもアプリ内のイベント処理や描画の完了までは保証しません。E2E では入力後の期待要素を各 OS で検証します。

### ロック解除後の消灯からの復旧

[SimulatorScreen](../Sources/DevicesCore/SimulatorScreen.swift) は診断で解除済みかつ消灯中の場合だけ復旧を受け付けます。CLI とプレビューの両方で、セッションのコマンドと手動操作を排他します。診断だけで入力を送りません。

復旧時は状態が 1 秒後も続くことを確認し、SimulatorKit でロックボタンを 1 回押します。2 秒以上待ち、ロックと消灯を確認してから再点灯します。ロック画面の点灯後に上へスワイプし、解除、点灯、複数フレームの受信を確認します。状態を確認できないときにボタン操作を繰り返すことはありません。通常の静止画やアプリ内のフリーズは対象外です。

## iOS の入力

[LiveTouch](../Sources/DevicesCore/LiveTouch.swift) は CoreSimulator の端末情報が更新されたら、次の押下前に HID 接続を開き直します。メタデータを確認できない場合は操作ごとに接続を開きます。ドラッグの途中では接続を切り替えません。映像の取得に失敗すると、スクリーンショットの定期更新に切り替えます。

[SimulatorAutomation](../Sources/DevicesCore/SimulatorAutomation.swift) はホーム、文字入力、UI ツリー、ラベル・ID 検索に XCTest を使います。HID を開けなかった場合も、指を離した時点で開始位置と終了位置を XCTest に渡します。すでに送信を試みた操作は二重入力を避けるため再送しません。XCTest ではドラッグ途中の軌跡は再現できません。

補助プロセスは Xcode とソースごとにビルドを再利用します。ビルドは最大 120 秒、ワーカーの準備は 40 秒、個々の要求は 10 秒待ちます。端末ごとにロックし、要求ごとに別ディレクトリを使います。無操作のまま 45 秒経つと終了します。タイムアウトしたワーカーの応答は次の操作に流用しません。SimulatorKit、前面アプリの取得、テキスト入力先の判定には非公開 API が含まれるため、Xcode 更新時に動作確認が必要です。

## Android の入力

[AndroidConsole](../Sources/DevicesCore/AndroidConsole.swift) は管理中のエミュレータのループバックアドレスに接続します。認証の前に、記録した PID とプロセス開始時刻、および接続元・接続先のポートに一致する接続をエミュレータが保持していることを確認します。[公式コンソールの認証](https://developer.android.com/studio/run/emulator-console) に使うトークンは既定のファイルから読み、ログやプロセス引数には含めません。

プレビューごとに接続を維持し、押下・移動を `event mouse` の左ボタン押下、解放をボタンなしとして送ります。表示の回転を戻した物理座標を使います。画面寸法を照合できないときや認証・コマンド確認に失敗したときは ADB シェルを使います。送信中のエラーで同じ操作を別経路に再送することはありません。

## セッションの確保

同じセッション保存先で、端末の重複照合と割り当ての保存をファイルロックでまとめます。割り当ては `session close` まで続きます。重複した iOS は元の機種とランタイムを使って新規作成し、Android は同じ AVD を空きポートで読み取り専用起動します。旧バージョンで割り当てが重複した場合は新しい記録を優先し、終了後も古い画面には再接続しません。

端末の起動は確保の保存後に行い、起動を待つ間も別の端末を確保できます。アプリは保存時のプロセス間通知で再読み込みし、期限切れや強制終了のように書き込みを伴わない変化は定期確認で拾います。 [セッションの保存と監視](../Sources/DevicesCore/DeviceSessions.swift)

事前起動は通常の割り当てと同じロックで、未割り当ての停止端末だけを予約します。別プロセスが起動と入力診断を待ち、並行して期限を監視します。利用開始と停止はセッション単位で排他し、停止前には保存した UDID と `launchd_sim` の PID、プロセス開始時刻を再確認します。途中で再起動された端末は停止しません。監視が中断された場合は次の `session list`、iOS の `session start` または `session preboot` で期限切れの予約を回収します。[起動の識別](../Sources/DevicesCore/SimulatorPreboot.swift)

## Android セッションの分離

[AndroidSessionAVD](../Sources/DevicesCore/AndroidSessionAVD.swift) はテンプレートのディスクと Quick Boot のメタデータをセッション ID ごとに複製します。同じ APFS ボリュームでは変更した部分だけが追加領域を使います。ボリュームが異なる場合などは通常のファイルコピーになるため、空き容量と待ち時間が必要です。ロック中のテンプレート、シンボリックリンク、外部の書き込み先を指定したディスクは拒否します。

専用の `.ini` から複製先を参照し、起動する子プロセスだけに `ANDROID_AVD_HOME` を渡します。`-read-only` と `-no-snapshot-save` を併用します。Full HD は保存した画面の幅、高さ、密度を確認し、ランタイムの互換性はエミュレータが判定します。起動中の端末から新しいスナップショットは作りません。

`session close` と起動失敗時には、管理台帳のセッション ID、AVD 名、プロセス ID、開始時刻を確認します。自分が起動したプロセスの終了を確認してから専用コピーを破棄します。停止が間に合わない場合はコピーを残してエラーを返し、再度 `close` できます。既存端末や以前のバージョンで作成したセッションには適用しません。

## 軽量セッションの適用範囲

`session start --slim` はセッション ID を名前に含む iOS 27.0 端末を新規作成します。端末の確保と保存後に、セッション単位のロックを保持したまま起動し、[SimulatorSlim](../Sources/DevicesCore/SimulatorSlim.swift) が端末 ID、名前、ランタイム、起動状態を照合します。ユーザーからサービス名やファイルパスは受け取りません。

軽量化の前後で、対象サービスの登録と無効化設定を検証します。`launchctl bootout` に渡す plist は対象ランタイム内でラベルを照合します。`disabled.plist` は編集しません。PosterBoard は停止対象に含めません。

`--slim` での壁紙の事前描画は iOS 27.0 ビルド `24A434` に限って抑えます。`--keep wallpaper` の指定がなく、新規端末で対象キーの不在を確認できた場合だけ、セッションに設定の所有を記録します。起動完了待ちと並行してサービスを確認し、停止処理とゲストの `com.apple.PosterBoard.unprotectedUserDefaults` への `KEYNOTE_MODE` の設定を実行します。起動途中で確認できなければ、起動後に再確認してから適用します。起動と設定が両方完了してからサービスと設定値を照合します。

明示した端末が使用中で、同じ機種のシミュレータを新規作成するときも、同じビルドに限って壁紙更新を軽減します。全サービスを保持します。`simulator:auto` や事前起動はこの経路に入りません。

初回起動中に設定が消えることがあるため、起動要求後に監視プロセスが `bootstatus` を待ちます。監視が中断した場合は `session wait` が同じ処理を引き継ぎます。起動待ち中は終了操作を妨げません。起動後はセッションごとのロックで終了処理と排他し、割り当てと端末を再照合します。キーが未設定なら、書き込む前に所有を記録します。書き込み後に真偽値を検証し、`wallpaperSetupPending` を解除します。起動後に既存値を検出した場合は所有せず、終了時も変更しません。

`session close` と起動失敗時の復旧は、セッションの所有権、管理台帳、端末名、ランタイムを照合します。専用端末の停止後、壁紙設定を所有するセッションだけが `simctl spawn --standalone` で対象キーを削除し、不在を確認します。このモードは Xcode 27 で非推奨のため、新しいランタイムへの対応時には復元方法も検証します。旧セッションには所有記録がないので変更しません。復元に失敗した場合はセッションを閉じず、再試行できるようにします。

Xcode 27 では `simctl` が Bash スクリプトです。`xcrun --find simctl` が選択したスクリプトの先頭が `#!/bin/bash` の場合、そのファイルを引数として Bash に渡します。Xcode のバージョン確認と初期設定処理も実行されます。実行ファイルなど形式が異なる場合は `xcrun simctl` をそのまま使います。


## E2E の同期とキャンバス録画

`session e2e` は手動入力を停止し、実行ごとに専用ディレクトリを作ります。[同期処理](../flows/sync.mjs) はテスト名、ステップ番号、操作名を照合して開始と結果確認をそろえます。片方の検証が失敗すると、もう一方が待ち合わせで停止します。ディレクトリはコマンドの終了時に破棄します。

[CanvasRecording](../Sources/DevicesVideo/CanvasRecording.swift) はプレビューと同じ映像ソースを開き、全端末の初回フレームを保存してから子プロセスを起動します。[CanvasMovie](../Sources/DevicesVideo/CanvasMovie.swift) が共通の時計で全画面を合成し、時刻付きの H.264 フレームを MP4 に書きます。画像が変わらない区間は直前のフレームを保持します。画面録画の権限や前面ウィンドウには依存しません。
