# SoundWalk（Strolly）

歩きながら聴いた曲が、地図上のどこで再生されていたかを記録する iOS アプリ（iOS 17+ / SwiftUI / SwiftData / MapKit / MusicKit）。画面に出る名前は Strolly（2026-11-01 に Footnote から変更）。コードの型名（`FootnoteLogo` など）・ウィジェットの種類の ID・バックアップの拡張子 `.footnote`・バンドル ID は、前の名前のまま（入れ直したウィジェットや前のバックアップが使えなくならないように）。

**記録ルール**: 0秒から最後まで、スキップや大きなシークなしで聴き切った曲だけを記録する。一時停止と5秒以内の小さなシークはよい。クロスフェードによる早めの曲送りは完走扱い、1曲リピートは完走ごとに別の再生として記録する。対象はアプリの中のプレイヤー（Apple Music）で鳴らした曲。

**常時記録**: 記録ボタンはない。イントロで位置情報を許可したあとは、アプリを開いていなくても記録を続ける（設定の「常時記録」でオフにできる）。アプリが止まっていた間の曲は記録できない（Apple Music には聴いた時刻の分かる履歴がない）。

## 主な機能

- **地図**: 曲ごとのルートとジャケットの吹き出し、今日の足跡、記録閲覧モード（日付・時間帯で絞る）
- **ルートの補正**: GPS の揺れを道に、電車に乗っていた区間を線路に沿わせる。歩数と動きの種類も使う
- **プレイヤー・歌詞**: ミュージックアプリに寄せたプレイヤー、Apple Music の歌詞（音節ごとのアニメーション・後ろの声・訳と読み）、地図の1行の歌詞
- **Apple Music**: ホーム・新着・ラジオ・検索・アルバム・アーティスト・プレイリストのページ、曲の「…」メニュー、街のチャート、Dolby Atmos・ロスレスの印、SharePlay で一緒に聴く
- **記録を見る・使う**: 日ごとの一覧、ルートの再生、プレイリストに保存、GPX 書き出し、週の振り返り、前に曲を聴いた場所で知らせる、ウィジェット、Siri・Spotlight
- **電池**: 何も鳴らしていない間は位置の取得を止め、鳴らしていても止まっている間は GPS を弱める

## セットアップ

## セットアップ

1. `brew install xcodegen` → `xcodegen generate` → `SoundWalk.xcodeproj` を開く
2. 実機で実行（署名のチーム `DEVELOPMENT_TEAM` は project.yml に書いてある。別の人が使うときは自分のチームIDとバンドルIDに書き換える）（バックグラウンドでの再起動は実機でしか確かめられない。シミュレータでの確認は下の「シミュレータで確かめる」）
3. 初回起動時のイントロ（4枚）の最後の1枚で、Apple Music（必須）・位置情報・モーションとフィットネスを設定する。詳しくは [docs/screens.md](docs/screens.md) の「イントロ」
   1. アプリの説明
   2. 記録できる場面・できない場面（`RecordingLimits`。設定からも開ける）
   3. 位置情報の許可（「Appの使用中は許可」→「“常に許可”に変更」＋「正確な位置情報」オン）
   4. 歩数と動きの許可
   5. 使い方のヒント（設定はホームの右上）
4. MusicKit を使うため、Apple Developer の Identifiers で App ID の App Services の「MusicKit」をオンにしておく
5. ウィジェットとの受け渡しに App Group（`group.com.ryotahamaguchi.soundwalk`）、SharePlay に Group Activities を使う。自動の署名なら Xcode が App ID に付ける

## テスト

```sh
cd Packages/SoundWalkCore
swift test
```

アプリのビルド（シミュレータ）: `xcodegen generate` のあと `xcodebuild -project SoundWalk.xcodeproj -scheme SoundWalk -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build`

## ドキュメント

| ファイル | 中身 |
| --- | --- |
| [docs/architecture.md](docs/architecture.md) | フォルダの役割・データの流れ・軽く動かす工夫 |
| [docs/recording.md](docs/recording.md) | 常時記録・完走の判定・ルートの切り出し・電池・飛行機と建物の中 |
| [docs/route-matching.md](docs/route-matching.md) | 道沿いの補正・歩数と動き・電車の区間 |
| [docs/apple-music.md](docs/apple-music.md) | 再生・カタログ・歌詞・ミュージックのページ・Apple Music だけの機能 |
| [docs/screens.md](docs/screens.md) | 設定・地図・1行の歌詞の画面 |
| [docs/records.md](docs/records.md) | 記録の一覧・ルートの再生・振り返り・場所の思い出・ウィジェット・Siri と Spotlight |
| [docs/app-icon-design.md](docs/app-icon-design.md) | アプリのアイコンの考え方（キャラクターのアイコンの3つのコツ） |
| [docs/top-edge-blur.md](docs/top-edge-blur.md) | 上端のぼかし（iOS 27 の作り方の種類と、このアプリの決まり：`.soft` に統一） |
| [docs/development.md](docs/development.md) | デモモード・シミュレータでの確かめ方・テストと CI |
