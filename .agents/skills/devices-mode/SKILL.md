---
name: devices-mode
description: devices プロジェクトの開発モード。$devices-mode を指定したときに使う。pstack の作業手順、DCA による設計、no-comments によるレビューを適用する。
---

# Devices mode

作業を始めるときは、依頼とプロジェクトの資料から対象、守るべき条件、完了を確かめる方法を把握する。資料から確かめられない仕様や実行環境は未確認として扱う。

## 作業の進め方

- Codex のスキル一覧から `$pstack:poteto-mode` を読み、依頼に合うプレイブックを使う。サブエージェントのモデルは `AGENTS.md` の役割別設定に従う。
- 開発では判断契約（DCA）を使う。新しい業務フローの設計は `$dca:model`、DCA を適用済みのフローの仕様変更は `$dca:change`、既存フローの段階移行は `$dca:refactor` を参照する。どの工程から始めるか判断できないときは `$dca:guide` を使う。
- コードレビュー前に、変更したファイルや差分を対象に `$pstack:no-comments` を適用する。Codex で `comment-sicko` を直接指定できない場合は、pstack に同梱された `agents/comment-sicko.md` を Codex のサブエージェントに渡す。

## 確認と報告

変更した成果物を、実際に使うときの入口から確認する。変更の目的と確認結果を短く報告し、確認に必要な環境や入力が足りなければ、その条件と未確認の項目を示す。
