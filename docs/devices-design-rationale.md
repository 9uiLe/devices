# Devices Design の設計判断

Devices では、macOS の画面で端末を選んで直接操作する人と、CLI で端末を確保して検証を実行するエージェントが、同じ端末を扱う。デザインを評価するには、画面の見え方に加え、誰がどの端末を操作し、結果をどこで確認できるかを追う必要がある。 [Devices の使い方](../README.md) · [端末グループの構成](architecture.md)

## pstack の背景と変遷

pstack は Lauren Tan の作業スタイルを Cursor プラグインとして配布するために始まった。初版から `poteto-mode` が依頼に合うプレイブックを選び、必要なスキルを呼ぶ。調査、設計、複数案の比較、検証を個別のスキルとして持ち、作業をまたいで使う原則も独立している。 [初回導入 PR #73](https://github.com/cursor/plugins/pull/73) · [初回コミット `24bd6eb8`](https://github.com/cursor/plugins/commit/24bd6eb895d63a6e76fabfea2cb344384d177d79)

| 履歴 | 確認した変更 | Devices Design に採用した判断 |
| --- | --- | --- |
| [PR #99](https://github.com/cursor/plugins/pull/99) · [コミット `0fe5b8a0`](https://github.com/cursor/plugins/commit/0fe5b8a0) | `architect` が利用例を先に書き、型とモジュール境界をそこから導くようにした。 | 画面の操作手順や CLI の実行例を先に示し、必要な状態と公開する結果を決める。 |
| [PR #122](https://github.com/cursor/plugins/pull/122) · [コミット `318e8f74`](https://github.com/cursor/plugins/commit/318e8f74) | 試作を画面案から実行時の挙動にも広げた。 | UI の配置だけでなく、端末の起動状態や部分失敗を同じ初期条件から比較する。 |
| [PR #164](https://github.com/cursor/plugins/pull/164) · [PR #175](https://github.com/cursor/plugins/pull/175) · [PR #495](https://github.com/cursor/plugins/pull/495) | 公開の設計ガイドを追加し、構造が異なる案、公開インターフェースが隠す複雑さ、状態所有の分散を設計時に検討するようにした。 | 案を増やす価値があるときに、操作順や責務が異なる案を出して比較する。 |
| [PR #602](https://github.com/cursor/plugins/pull/602) · [PR #606](https://github.com/cursor/plugins/pull/606) | `in-your-own-words` を導入し、その後、毎回の確認待ちを外して利用者の目標と課題の言い換えに絞った。 | 入口で目的を短く言い換え、調べられることから進める。 |
| [PR #637](https://github.com/cursor/plugins/pull/637) · [PR #704](https://github.com/cursor/plugins/pull/704) · [PR #1249](https://github.com/cursor/plugins/pull/1249) | Claude Code 用の生成ツリーを追加し、文書と配布ツリーの照合を導入した。後に `architect` と `poteto-mode` の手順を短くし、役割を整理した。 | 運用に必要な指示を各工程に置き、配布形式は Devices が使う Codex に合わせる。 |

## 現行の構成

調査対象はインストール済みの pstack `0.15.50` と、上流の `cursor/plugins` のコミットおよび PR。配布物では `skills/poteto-mode/SKILL.md` がルーティングを担い、`playbooks/` に作業別の手順がある。`architect` や `arena` は設計や独立案の比較を担い、`principle-*` には複数の手順で再利用する原則がある。`agents/` にサブエージェント定義、`docs/guide/` に利用ガイドがある。上流は Cursor と Agent Plugins のマニフェストを持ち、Claude Code 用を `harness/pstack/claude-code` に生成する。調査時点で、上流の Codex 向け生成ツリーは提案段階だった。 [pstack の配布構成](https://github.com/cursor/plugins/tree/eb55343ae3a4756eb49fee9367d1e870992414b4/pstack) · [Codex 対応の提案 PR #1143](https://github.com/cursor/plugins/pull/1143)

## Devices への適用

Devices では、選択と表示を SwiftUI が扱い、端末の照合と個別の操作結果を Rust Core が扱う。エージェントの端末確保は Swift が担当する。この境界を踏まえ、各工程が実際の入口、状態の所有元、結果の観測先を指すようにした。 [端末グループの構成](architecture.md)

一つの長いスキルにまとめる案では、すでに課題が分かっているときも全工程を読む必要がある。pstack のように入口と工程を分ければ、既存の試作の検証や案の比較から始められる。Devices Design は入口と五つの工程を同梱し、設計が固まった後は既存の開発手順と検証手順に引き継ぐ。工程間の参照はプラグイン内で完結する。Codex のローカルマーケットプレイスを配布の入口にした。 [設計の入口と工程](../plugins/devices-design/skills/design/SKILL.md) · [Devices の開発スキル](../.agents/skills/devices-mode/SKILL.md) · [Codex のローカルプラグイン仕様](https://developers.openai.com/plugins/build/plugins#install-a-local-plugin-manually)
