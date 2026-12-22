# Devices 開発者向け仕様書

インストールから操作までの手順は [README](../README.md) を参照してください。

## macOS アプリ

![左にセッション一覧、右に iOS と Android のライブ画面と操作ボタンが並んだ Devices](images/devices-workspace.png)

2026 年 12 月 5 日、検証用の iOS シミュレータと Android エミュレータを割り当てたセッションを撮影。

CLI で作ったセッションがサイドバーに表示されます。ペアでは CLI の指定順にかかわらず iOS が左に並びます。**エージェント使用中** は `session exec` が実行中、**利用期限切れ** は解放されていない確保が期限を過ぎた状態です。端末やセッションの検出に失敗した場合は、サイドバーの **検出時のメッセージ** を開いてください。

画面を自動操作する場合、セッション行は `session-<UUID>`、プレビューは `preview-<device-id>` で識別できます。入力、キャプチャ、セッション解放後の挙動は [デスクトップ E2E](../e2e/desktop-app.e2e.ts) で確認できます。

## CLI の出力と失敗時の扱い

コマンドの構文は `devices --help`、端末追加の構文は `devices add --help` で確認してください。JSON を読む場合も終了コードを確認してください。

- `list --json` は検出済みの端末を `devices` に、検出時の問題を `issues` に出力します。
- `boot <simulator> --measure` は `initialState` と `bootStatusSeconds` を出力します。端末一覧の取得時間は除きます。`--no-wait` と併用できません。
- `inspect <simulator>` は対象の `launchd_sim` とその子孫の `ri_phys_footprint` を合計して `physicalFootprintBytes` に出力します。`sampledProcesses` と `skippedProcesses` は取得できたプロセス数と、列挙後に終了したなどの理由で取得できなかった数です。計測中にプロセス構成は変化します。
- `features` は機能ごとにサービスを `registered`、`disabled`、`unverified` に分類します。停止中でもオンデマンドで起動できる登録済みのサービスを含みます。`unmetRequirements` は `--requires` のうち、登録を確認できなかった機能の一覧です。
- `capacity` は `settingsPath` と、プラットフォームごとの `used`、`limit`、`remaining` を出力します。
- `add both` の途中で失敗した場合も、追加済みの端末 ID は `ios` または `android` に出力されます。再実行前に `devices list` で再利用できる端末を確認してください。
- `session start` の起動要求が失敗しても、セッションの確保は残ります。`startup.failed` を確認し、作業を中止する場合は出力された `id` で `session close` を実行してください。端末を使うコマンドの前には `session wait` で起動完了を確認してください。
- `session exec` は子プロセスの終了コードを返します。子プロセスの Devices CLI は割り当て済みの端末だけを一覧に表示し、他の端末への操作は一括操作も含めて拒否します。セッション外の CLI や直接呼び出した外部ツールにはこの制限はありません。
- `session release` と期限切れはエージェントの利用状態だけを変えます。`session close` はセッションを終了し、専用 Android の作業コピーを破棄します（[終了時の扱い](sessions.md#確保と終了)）。実行中の `session exec` がある場合は終了できません。
- `batch` は指定順の結果を返し、一台でも操作を完了できなければ非ゼロで終了します。`outcome.unavailable` は実行前に停止したことを、`outcome.failed` は実行したプロセスがエラーを返したことを示します。再実行前に端末の実際の状態を確認してください。

CLI の `record` は `.mp4` のファイル名を要求します。固定ツールチェーンの iOS 27.0 シミュレータで 1 秒録画したとき、出力の実際のコンテナは QuickTime でした。macOS アプリの録画ボタンは別の録画経路を使います。

セッションの保存先を分ける場合は、CLI とアプリの両方に絶対パスの `DEVICES_SESSION_HOME` を指定してください。

## 実装と検証の入口

| 対象 | 参照先 |
| --- | --- |
| CLI とセッション | [CLI](../Sources/DevicesCLI/main.swift)、[セッション](../Sources/DevicesCore/DeviceSessions.swift) |
| 端末の照合、操作、描画 | [構成と設計判断](architecture.md) |
| ビルド環境と固定バージョン | [Nix 環境](../flake.nix)、[ツールチェーン検査](../scripts/check-toolchain.sh) |
| E2E の実行 | [E2E の手順](e2e.md#端末操作の-e2e-を実行する)、[実行環境と導入記録](e2e-adoption.md) |
