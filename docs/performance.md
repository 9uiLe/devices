# ミラーリングの性能

計測用ツールは Nix シェルが提供します。iOS は `./scripts/dev.sh`、Android は `./scripts/dev.sh --android` でシェルに入ってから計測します。

## 環境と結果

Apple M1 Pro、macOS 27.0、Xcode 27.0 で確認しました。iOS の対象は iPhone 18 Pro、iOS 27.0 です。Android の対象は Android Emulator 31.2.10、API 32、arm64 の 720 × 1280 エミュレータです。Android エミュレータはホスト GPU で起動しました。

| 計測位置 | 比較条件 | 中央値 | 範囲 |
| --- | --- | ---: | ---: |
| iOS フレーム受信 | AXe JPEG、30 fps 指定、原寸、5 回 | 5.50 fps | 1.00–9.00 fps |
| iOS フレーム受信 | IOSurface、原寸 1206 × 2622、5 回 | 60.00 fps | 60.00–60.50 fps |
| Android フレーム受信 | 非圧縮 RGB、720 × 1280、5 回 | 44.17 fps | 35.26–52.69 fps |
| Android フレーム受信 | 非圧縮 RGB、360 × 640、5 回 | 59.61 fps | 59.14–60.23 fps |

iOS では同じ UIKit アニメーションを流し、各方式を 4 秒ずつ交互に測りました。IOSurface の受信間隔は中央値 16.66 ms、各回の p95 の中央値 23.09 ms です。別の 20 秒試行では 1,180 フレームを受信しました。AXe はフレームごとにスクリーンショットを JPEG に変換し、ネイティブ経路は CoreSimulator の描画通知を受信します。他のシミュレータの起動検証も同じ Mac で走っていたため、処理の内訳や倍率の一般化には使えません。

Android は動く WebView で各方式を 5 秒ずつ交互に測りました。長辺 640 px の設定では、受信フレームの中央行が変化した回数は中央値 57.03 回/秒でした。10 試行とも受信エラーは 0 件です。元の解像度では受信 RGB データの転送量が増え、取得と転送を含む経路全体で速度が落ちました。ゲストの描画、転送、Mac 側のコピーそれぞれの負荷は未分離です。別の iOS シミュレータの起動やビルドが重なった再計測では、原寸の中央値は 9.38 fps、長辺 640 px は 36.09 fps でした。Mac のウィンドウへの提示速度は計測していません。

参照サイトの 0.25 ms、1,200 フレーム中 2 フレームの欠落、タップへの 1.6 ms の追加は、USB 接続した実機 iPhone での公開値です。今回のシミュレータの受信間隔とは計測位置と条件が異なります。Android の 60 fps は今回の受信測定の目標にしました。[Device MCP の公開値](https://devicemcp.ai/ja)

## 再現する

起動済みの iOS シミュレータの UDID を指定します。最初のコマンドは動く計測用アプリをインストールして起動します。次のコマンドは同じアニメーションに対して各経路を 5 回ずつ計測します。AXe バイナリは `DEVICES_AXE` または `PATH` で見つかるようにしてください。

```sh
./scripts/run-simulator-benchmark.sh "$udid" 20
./scripts/compare-simulator-mirror.py "$udid"
```

同じ条件に近づける場合は、Android エミュレータを `emulator -avd "$avd" -gpu host` で起動します。Android では [計測用 HTML](../scripts/android-benchmark.html) をエミュレータのブラウザに表示します。次のコマンドに `adb` の絶対パスとエミュレータ ID を渡してください。

```sh
mkdir -p .build/benchmarks
/usr/bin/xcrun swiftc -O -swift-version 6 Sources/DevicesApp/AndroidFrames.swift \
  scripts/AndroidFrameBenchmark.swift -o .build/benchmarks/android-frame-benchmark
.build/benchmarks/android-frame-benchmark "$(command -v adb)" "$emulator_id"
```

## iOS シミュレータの軽量起動

参照サイトは、標準起動から軽量起動に切り替えると、メモリ 8.8 GB → 5.1 GB、プロセス数 206 → 122、最初の 1 分間の CPU 時間 245 秒 → 154 秒、初回起動 37.6 秒 → 26.9 秒と報告しています。参照側は M5 Max と iPhone 17 Pro を使っています。[Device MCP の軽量起動](https://devicemcp.ai/blog/slim-ios-simulators)

M1 Pro の iPhone 17 Pro でウォーム起動を 1 組試した結果は、標準 → 軽量で物理フットプリント 2.07 GB → 1.29 GB、プロセス数 206 → 141、生存プロセスの CPU 時間は約 330 秒 → 約 198 秒でした。起動完了は 4.97 秒 → 4.87 秒でした。並行負荷がある状態の探索試行で、収集時間を計測していないため、安定した改善率や参照サイトとの同条件比較には使えません。初回起動は未計測です。

Xcode 27 の `simctl boot --disabledJob` は、iOS 27.0 で試した指定を適用しませんでした。起動前に CoreSimulator の端末別設定を直接編集した場合は設定が反映されましたが、起動中に設定を戻すだけでは、終了時の書き戻しで次の起動にも無効化が残りました。この方式は、専用のシミュレータを作る計測スクリプトに限定しました。アプリと CLI の通常起動は既存の設定を使います。

```sh
./scripts/benchmark-slim-boot.py --runs 1
```

計測は起動開始から 60 秒後を基準に行います。スクリプトは `launchd_sim` 以下でその時点に生存しているプロセスの数、物理フットプリント、CPU 時間を集計します。終了済みプロセスの CPU 時間は計測に含めていません。初回起動を比較するには `--fresh` を指定します。
