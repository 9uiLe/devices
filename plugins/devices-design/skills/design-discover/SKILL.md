---
name: design-discover
description: Devices のデザイン課題を調べるため、macOS アプリや CLI で現行の操作をたどり、端末やセッションの状態を確認する。根拠のある現状整理が必要なときに使う。
---

# 現状の操作を調べる

1. `README.md` で利用者の入口を、`docs/architecture.md` で状態と処理の所有元を確認する。設計対象の操作だけを、入口から結果までたどる。
2. GUI では `Sources/DevicesApp/DevicesApp.swift` の単体選択、保存済みグループ、エージェントのセッションから関係する経路を選ぶ。CLI では `Sources/DevicesCLI/main.swift` または `SessionCommands.swift` から同じ目的の操作をたどる。結果や制約の発生元が必要なら `Sources/DevicesCore/` と `Rust/DevicesCore/src/lib.rs` まで確認する。
3. 実行環境が使えれば、既存の操作で利用者と同じ手順を再現する。GUI は `.cursor/skills/verify-devices/SKILL.md` と該当する機能の手順を使う。CLI は `devices --help` と README を使い、操作対象の ID と端末の状態を記録する。画面、アクセシビリティツリー、CLI 出力、コードのうち、何から得た事実かを記す。利用者からの報告と作業中の推測も区別する。

現在の手順と観測、影響する操作面と端末状態、根拠の場所、再現に足りない条件を渡す。作業場所に Git 履歴がある場合は、現行仕様の理由が設計を左右するときだけ関連する差分を調べる。
