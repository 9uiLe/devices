# 4 台の操作と描画の計測

MacBook Pro（M1 Pro、10 コア、16 GB）で iOS 27.0 の iPhone 17 Pro シミュレータ 2 台と Android 12L、API 32 のエミュレータ 2 台を起動した。計測時は Android Emulator 31.2.10 を使用した。アプリと CLI は release ビルドを使った。iOS には動く図形の計測アプリを表示し、Android にはストップウォッチを表示した。

## 操作の完了時間

ライトとダークを交互に切り替え、各試行の後で各 OS の有効な外観を直接確認した。各方式を 6 回実行した。時間は CLI を呼び出してから全台の CLI が返るまでの時間で、検証の問い合わせは外に置いた。

| 実行方式 | 1 回目の中央値（最小–最大） | 2 回目の中央値（最小–最大） |
| --- | ---: | ---: |
| 旧 CLI を 4 プロセスで並行実行 | 964 ms（818–1,265） | 1,073 ms（883–1,861） |
| Rust Core の 1 バッチ | 570 ms（490–1,398） | 836 ms（488–2,649） |
| 旧 CLI を 4 回逐次実行 | 2,727 ms（2,591–3,029） | 3,490 ms（3,109–4,694） |

旧 CLI の並行実行に比べ、バッチの中央値は 1 回目で 41%、2 回目で 22% 短い。両計測で各方式を 6 回ずつ実行し、4 台が同時にコマンドを実行していた区間は全バッチで 106〜1,219 ms あった。旧 CLI は各プロセスで端末一覧を取得し、バッチは一覧を一度取得する。比較には子プロセス数と一覧取得方式の差が含まれる。範囲は重なり、2 回目の最長試行ではバッチの方が遅かった。

各端末のコマンド区間を Rust Core 内で比較した。1 回目は、単体条件から 4 台条件で中央値が iOS で 194→287 ms と 209→270 ms、Android で 138→169 ms と 126→161 ms だった。2 回目は iOS で 310→315 ms と 291→410 ms、Android で 226→350 ms と 177→387 ms だった。単体と同じ応答時間という条件は満たしていない。旧 CLI では、端末ごとの区間には CLI の起動と一覧取得も含まれるため、比較には全体時間を使う。

## 描画

4 台同時表示の値は試作時の記録。現行版で同時表示できるのは iOS と Android の各 1 台。

各端末について、5 秒の計測窓を 5 回採った。表のフレーム間隔は計測窓ごとの p95 の中央値。この計測では Android 映像の長辺をグループ表示で 512 px、単体表示で 640 px に設定した。現在は共有メモリ経由で原寸を表示し、ADB 経由の場合はペア表示で 960 px、単体表示で 1280 px を上限とする。

| 端末 | 単体 fps の中央値 | 4 台表示 fps の中央値（最小–最大） | 4 台表示のフレーム間隔 |
| --- | ---: | ---: | ---: |
| iOS 1 | 59.98 | 59.94（55.34–59.98） | 20.83 ms |
| iOS 2 | 未計測 | 59.98（54.94–60.05） | 21.25 ms |
| Android 1 | 29.17 | 30.01（29.93–30.04） | 41.90 ms |
| Android 2 | 未計測 | 29.99（29.89–30.06） | 40.45 ms |

4 台表示の試作で iOS は毎秒 60〜62 フレームを受信したが、タイマーで描画を駆動した版は約 7 fps まで落ちた。IOSurface を受信すると描画を予約し、待ち行列には端末ごとの最新フレームだけを保持する方式に変更した。変更後は同じ 4 台で約 60 fps に戻った。比較時刻によってホストの負荷が変わったため、描画方式や Android の解像度調整それぞれの単独効果は分離していない。計測した表示経路は Metal と CALayer なので、Mac の UI を UIKit に置き換える判断には至っていない。

## 再現

`./scripts/dev.sh --android` で Nix シェルに入る。両 iOS シミュレータと両 Android エミュレータを起動する。`devices list --json` で対象の ID を確認する。

```sh
python3 scripts/e2e-group.py --cli .build/release/devices \
  --baseline /path/to/legacy/devices --output .build/multi-device-e2e \
  "simulator:$ios_1" "simulator:$ios_2" android:emulator-5554 android:emulator-5556
```

現行版で描画を測る場合は、iOS シミュレータに `./scripts/run-simulator-benchmark.sh "$udid" --launch-only` で計測用アプリを表示し、Android エミュレータのストップウォッチを開始する。Mac アプリを閉じてから、ログを指定して起動する。単体表示と iOS・Android のペア表示をそれぞれ 30 秒以上開く。

```sh
/usr/bin/open --env DEVICES_FRAME_PROBE=1 --env "DEVICES_AXE=$DEVICES_AXE" \
  --env "DEVICES_ADB=$DEVICES_ADB" --env "DEVELOPER_DIR=$DEVELOPER_DIR" \
  --stderr "$PWD/.build/preview-frames.jsonl" .build/Devices.app
python3 scripts/report-preview-frames.py .build/preview-frames.jsonl
```

フレーム計測は iOS のビデオレイヤーまたは Metal への描画送信と Android の CALayer への新規フレーム設定を数える。ディスプレイの実測表示やタッチから画面反映までの時間とは計測点が異なる。
