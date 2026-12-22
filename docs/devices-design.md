# 操作フローの設計

Codex のプラグイン一覧で **Devices** をソースに選び、**Devices Design** をインストールします。CLI から設定する場合は、プロジェクトのルートで実行します。

```sh
codex plugin marketplace add .
codex plugin add devices-design@devices-local
```

新しい Codex セッションで `$devices-design:design` に設計したい操作を続けます。たとえば「`$devices-design:design` 並んだ端末の起動状況を見分けられる表示を設計して」と依頼できます。個別の工程から始める場合は、`$devices-design:design-compare` や `$devices-design:design-validate` を指定します。 [設計の入口](../plugins/devices-design/skills/design/SKILL.md) · [pstack の調査と設計判断](devices-design-rationale.md)
