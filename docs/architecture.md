# 端末グループの構成

CLI と SwiftUI は [DevicesCore](../Sources/DevicesCore/Devices.swift) を共有します。Swift 側でセッションの確保とネイティブ API のライフサイクルを扱い、[Rust Core](../Rust/DevicesCore/src/lib.rs) に端末の検出・照合と操作の実行を渡します。制御は C ABI 経由で、ライブ映像は [iOS の IOSurface と Metal、Android の共有メモリと CALayer](../Sources/DevicesApp/SurfaceCanvas.swift) で処理します。ライブ映像を制御リクエストから分離すると、端末の操作にフレームの転送を伴いません。

## 操作と端末の照合

Android は同じポートを別の AVD が再利用できます。ポートから得た ID と AVD 名を照合し、前の端末に対する操作やプレビューを別の端末に引き継がないようにします。準備済みの操作と実行結果を型にする方針は [Decision Contract Architecture](https://github.com/9uiLe/decision-cntract-architecture) に沿っています。実行後に失敗した操作は端末の状態を変えている場合があるため、自動再送しません。 [照合と実行](../Rust/DevicesCore/src/lib.rs)

## Android のライブ映像

エミュレータが `-share-vid` をサポートしていれば、[共有メモリの読み取り処理](../Sources/DevicesApp/AndroidSharedVideo.swift) がポートに対応する領域を読み取り専用で開きます。端末の起動時刻より古いフレームや表示寸法と合わない領域は使いません。フレーム番号が変わったときだけ BGRA 画像をコピーし、画面の回転を反映します。コピー中に番号が変わった場合は次の画像を待ちます。描画待ちの画像は最新の 1 枚までです。

共有メモリが利用できない場合は従来の ADB 転送を使います。タッチ座標はどちらも Android の表示サイズを基準にします。

## Android の入力

[AndroidConsole](../Sources/DevicesCore/AndroidConsole.swift) は管理中のエミュレータのループバックアドレスに接続します。認証の前に、記録した PID とプロセス開始時刻、および接続元・接続先のポートに一致する接続をエミュレータが保持していることを確認します。[公式コンソールの認証](https://developer.android.com/studio/run/emulator-console) に使うトークンは既定のファイルから読み、ログやプロセス引数には含めません。

プレビューごとに接続を維持し、押下・移動を `event mouse` の左ボタン押下、解放をボタンなしとして送ります。表示の回転を戻した物理座標を使います。画面寸法を照合できないときや認証・コマンド確認に失敗したときは ADB シェルを使います。送信中のエラーで同じ操作を別経路に再送することはありません。

## セッションの確保

同じセッション保存先で、端末の重複照合と割り当ての保存をファイルロックでまとめます。割り当ては `session close` まで続きます。重複した iOS は元の機種とランタイムを使って新規作成し、Android は同じ AVD を空きポートで読み取り専用起動します。旧バージョンで割り当てが重複した場合は新しい記録を優先し、終了後も古い画面には再接続しません。

端末の起動は確保の保存後に行い、起動を待つ間も別の端末を確保できます。アプリは保存時のプロセス間通知で再読み込みし、期限切れや強制終了のように書き込みを伴わない変化は定期確認で拾います。 [セッションの保存と監視](../Sources/DevicesCore/DeviceSessions.swift)
