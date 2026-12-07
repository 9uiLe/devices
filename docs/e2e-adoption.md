# Devices の E2E 運用

[README の手順](../README.md#端末操作の-e2e-を実行する) で検証対象を選んでください。CLI の結果だけでなく、外観やホーム操作の結果を端末側でも照合します。画面の入力と保存の検証は [デスクトップ E2E](../e2e/desktop-app.e2e.ts) を実行してください。Android 録画中の再接続も検証する場合は `DEVICES_E2E_RECORDING_RECONNECT=1` を指定します。

## 実行環境

実行元アプリの権限は `./scripts/dev.sh --e2e ./scripts/test-e2e.sh --desktop --doctor` で確認できます。E2E のネイティブドライバは macOS のログインユーザー権限で動くため、レビュー済みのコードを手動で実行してください。 [E2E ランナー](../scripts/test-e2e.sh) · [e2e の信頼境界](https://github.com/e2e-inc/e2e/blob/main/SECURITY.md)

2026 年 12 月 3 日、CLI のプラットフォーム別並列テストと 4 台一括テストが通過しました。同じ Mac でデスクトップテストは `app.open()` で止まりました。最小の AppKit アプリで調べると、起動したウィンドウがアクティブな Space の外にあり、`AXWindows` は 0 件を返しました。

## 依存の導入記録

2026 年 12 月 3 日の導入時、`pnpm audit` と OSV で lockfile の 103 パッケージを照合し、該当する既知の脆弱性は 0 件でした。この Mac に入る 102 パッケージのレジストリ署名を検証し、ARM64 ドライバは lockfile と同じハッシュの配布物の来歴も照合しました。配布元への照合記録は当時の `.build/e2e-audit/` に保存しました。 [固定した依存](../e2e/pnpm-lock.yaml) · [OSV](https://osv.dev/) · [npm の来歴証明](https://docs.npmjs.com/viewing-package-provenance/)

依存の更新時は差分をレビューし、脆弱性、署名、ネイティブドライバの来歴を照合してください。モバイルエンジンを追加する場合は `agent-device` のアドバイザリも確認してください。 [e2e のサポート方針](https://github.com/e2e-inc/e2e/blob/main/SECURITY.md) · [agent-device のアドバイザリ](https://github.com/callstack/agent-device/security/advisories)
