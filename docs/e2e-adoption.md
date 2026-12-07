# Devices の e2e 運用

## 検証範囲

既定のテストは製品の `devices` CLI を操作する。iOS シミュレータ 2 台と Android エミュレータ 2 台を別々の e2e プロセスに割り当て、並列で実行する。`--four-device` を指定すると、一つの `devices batch` が 4 台を操作する。個別の実行区間と全台で重なった長さを操作ごとの JSON に記録する。外観とホーム画面の状態は `simctl`、AXe、`adb` で照合する。

検証用端末は `devices add ios`、`devices add android`、`devices add both` で追加する。E2E には `devices list` または `devices add` が返す端末 ID をそのまま渡す。iOS は `simulator:<UUID>`、Android は `android:emulator-<ポート>` を使う。実行前に `devices list` と照合し、管理対象に含まれない ID があればテストを開始せずエラーを返す。 [ペアの準備と実行](../README.md#devices-アプリの操作と保存を-e2e-で確認する)

`--paired` は iOS と Android を1台ずつ同じ e2e プロセスに割り当てる。複数のセットは別々のプロセスで同時に実行し、セットごとに結果を記録する。`--desktop --paired` は CLI で iOS と Android の混在セッションと単一プラットフォームのセッションを作り、各キャンバスに割り当てた端末だけが表示されることを確認する。

iOS のホーム画面は、AXe の `--minimal-keys` で `Home screen icons` を読み取って照合する。画面の確認は端末ごとに再試行し、1 回の取得には 8 秒、各端末の照合には 15 秒を割り当てる。失敗した端末 ID はテスト結果に記録する。

`--desktop` は CLI の `session start` で担当端末を指定し、`@e2e-dev/desktop` でセッションがキャンバスに反映されることを確認する。既定の 4 台指定と併用すると、iOS と Android を 1 台ずつの 2 セットにして並列で検証する。各端末のボタンで外観を切り替え、設定画面からホーム画面に戻る。各テストプロセスはアプリ、セッションの保存先、実行結果を分ける。 [デスクトップエンジンの仕様](https://github.com/e2e-inc/e2e/blob/main/docs/reference/desktop.mdx)

## Devices アプリの操作と保存

`--desktop-app ios`、`android`、`paired` は、独立したアプリと空のセッション保存先で始まる。各テストは CLI から作ったセッションの自動反映、割り当てたライブ画面とプラットフォームアイコン、解放後の表示を確認する。ペアでは Android を先に CLI に渡して iOS が画面左側に来ることを確認する。`all` は 3 構成を順に実行する。

各構成では指定した端末に実行専用 ID の検証用アプリを入れる。Devices のミラーをクリック・ドラッグし、キーボードボタンから文字を送る。端末から UI ツリーを取得して操作結果を照合し、終了時に検証用アプリを取り除く。保存ダイアログから作成した PNG を ImageIO で読み取り、端末側で取得した元のキャプチャ解像度と照合する。

録画中はミラーを操作して検証用アプリの画面を連続して変化させる。保存した iOS の MOV と Android の MP4 を AVFoundation で読み取り、動画トラック、再生時間、異なる時刻のフレームを確認する。ファイルは各構成の `artifacts/media` に保存する。

`DEVICES_E2E_RECORDING_RECONNECT=1` を付けると、録画中に指定した Android エミュレータの ADB 接続を張り直す。再接続後に録画を停止・保存し、同じ方法で MP4 を検証する。

`--desktop-app diagnostics` は、検証用バンドルに存在しない ADB のパスを指定して実行する。通常利用のアプリと Android SDK の設定には影響しない。

## 実行環境

既存の macOS ユーザーで、内容を確認したコードだけを手動実行する。`./scripts/dev.sh --e2e ./scripts/test-e2e.sh --desktop --doctor` で実行元アプリのアクセシビリティと画面収録の許可を確認できる。ウィンドウの設定は、実行ごとに異なる検証用アプリの識別子で保存する。Android と iOS の操作は、引数で指定したテスト用端末を使う。 [e2e の macOS 権限](https://e2e.com/examples/macos)

テストはロケータとアサーションを使う。モデル、MCP、クラウド端末の設定はなく、テレメトリを無効化している。起動時にシェルの環境変数を必要なものだけに絞り、e2e の設定と証跡の保存先を実行ごとに分ける。e2e とそのネイティブドライバはログインユーザーの権限で動く。Nix はツールを固定する。手動実行のネットワークや OS 権限は macOS の実行環境に従う。 [e2e の信頼境界](https://github.com/e2e-inc/e2e/blob/main/SECURITY.md) ・ [e2e のテレメトリ](https://github.com/e2e-inc/e2e/blob/main/docs/telemetry.mdx)

2026 年 12 月 3 日、CLI のプラットフォーム別並列テストと 4 台一括テストが通過した。同じ Mac でのデスクトップテストは `app.open()` で止まった。最小の AppKit アプリで調べると、テストプロセスが起動したウィンドウはアクティブな Space の外にあり、macOS の `AXWindows` は 0 件を返した。

## 依存と監査

Node.js `24.22.3`、pnpm `11.29.0`、`e2e 0.26.1`、`@e2e-dev/desktop 0.1.1` を固定している。`pnpm-lock.yaml` と `fetchPnpmDeps` のハッシュで依存を固定し、Nix の構築中に取得済み依存から `--offline --frozen-lockfile --ignore-scripts` でインストールする。lockfile の更新時は、pnpm が既定で設ける公開後の待機期間を適用する。初回導入で確認した e2e 配布物は、バージョンを指定して例外にしている。 [Nixpkgs の pnpm 手順](https://nixos.org/manual/nixpkgs/stable/#javascript-pnpm) ・ [pnpm の公開後待機期間](https://pnpm.io/settings#minimumreleaseage)

2026 年 12 月 3 日の導入時に `pnpm audit` と OSV で lockfile の 103 パッケージを照合し、該当する既知の脆弱性は 0 件だった。`pnpm audit signatures` はこの Mac に入る 102 パッケージのレジストリ署名を検証した。ARM64 ドライバは lockfile と同じハッシュの配布物について `npm audit signatures` で来歴証明も検証した。配布元への照合記録は `.build/e2e-audit/` に保存した。 [pnpm audit](https://pnpm.io/cli/audit) ・ [OSV](https://osv.dev/) ・ [npm の来歴証明](https://docs.npmjs.com/viewing-package-provenance/)

更新時は依存の差分をレビューし、脆弱性、配布元の署名、ネイティブドライバの来歴を照合する。e2e の修正対象は最新の 0.x マイナー。モバイルエンジンを追加する場合は、`agent-device` の公開アドバイザリも照合する。 [e2e のサポート方針](https://github.com/e2e-inc/e2e/blob/main/SECURITY.md) ・ [agent-device の公開アドバイザリ](https://github.com/callstack/agent-device/security/advisories)
