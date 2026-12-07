# 端末グループの構成

CLI と SwiftUI は [DevicesCore](../Sources/DevicesCore/Devices.swift) を共有します。Swift 側でセッションの確保とネイティブ API のライフサイクルを扱い、[Rust Core](../Rust/DevicesCore/src/lib.rs) に端末の検出・照合と操作の実行を渡します。制御は C ABI 経由で、ライブ映像は [iOS の IOSurface と Metal、Android の ADB と CALayer](../Sources/DevicesApp/SurfaceCanvas.swift) で処理します。ライブ映像を制御リクエストから分離すると、端末の操作にフレームの転送を伴いません。

## 操作と端末の照合

Android は同じポートを別の AVD が再利用できます。ポートから得た ID と AVD 名を照合し、前の端末に対する操作やプレビューを別の端末に引き継がないようにします。準備済みの操作と実行結果を型にする方針は [Decision Contract Architecture](https://github.com/9uiLe/decision-cntract-architecture) に沿っています。実行後に失敗した操作は端末の状態を変えている場合があるため、自動再送しません。 [照合と実行](../Rust/DevicesCore/src/lib.rs)

## セッションの確保

同じ端末を複数のセッションに確保しないよう、重複照合と保存をファイルロックでまとめます。端末の起動は確保の保存後に行い、起動を待つ間も別の端末を確保できます。アプリは保存時のプロセス間通知で再読み込みし、期限切れや強制終了のように書き込みを伴わない変化は定期確認で拾います。 [セッションの保存と監視](../Sources/DevicesCore/DeviceSessions.swift)
