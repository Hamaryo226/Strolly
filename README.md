# SoundWalk

歩きながら聴いた曲が、地図上のどこで再生されていたかを記録するiOSアプリ（iOS 17+ / SwiftUI / SwiftData / MapKit）。

**記録ルール**: 0秒から最後まで、シーク・スキップなしで聴き切った曲だけを記録。一時停止はOK、クロスフェードによる早めの曲送りは完走扱い、1曲リピートは完走ごとに別の再生として記録。Spotify Premiumのみ対応。

## 構成

```
Packages/SoundWalkCore/        UIに依存しない判定ロジック（swift test で検証）
  PlaybackModels.swift         TrackInfo / PlaybackSnapshot / PlayRun / CompletedPlay / MusicSource
  PlaybackTracker.swift        完走判定の状態機械
  RouteModels.swift            GeoPoint / PlayRoute（曲内位置⇔座標の変換）
  RouteSlicer.swift            再生ランの時間帯のルートを位置サンプルから切り出す
  RoadMatcher.swift            ルートを道に沿って補正（経路検索は LegRouter で差し替え可能）
SoundWalk/
  App/                         エントリポイント、ログイン状態（AppModel）
  Models/                      SwiftData（RecordingSession / LocationSample / PlaybackSnapshotRecord / TrackPlayRecord）
  Spotify/                     PKCE認証・トークン(Keychain)・Web API・SpotifySource(5秒ポーリング)
  Location/                    LocationRecorder（バックグラウンド連続取得）
  Recording/                   RecordingCoordinator（位置＋再生→判定→保存）、ProcessingQueue（ルート切り出し）
  Views/                       MapScreen（メイン）・PlayDetailSheet（シークバー連動）・HistoryView（判定結果一覧・設定）
```

### データの流れ

```
LocationRecorder ──────────────→ LocationSample
SpotifySource → PlaybackTracker → TrackPlayRecord (playing → pending / discarded)
                                        ↓ enqueue
                    ProcessingQueue + RouteSlicer → processed（PlayRoute保存）/ failed → Map
```

## セットアップ

1. `brew install xcodegen` → `xcodegen generate` → `SoundWalk.xcodeproj` を開く
2. Signing の Team を設定して実機で実行（位置情報のバックグラウンド動作はシミュレータでは確認しづらい）
3. 初回起動時のイントロ（5ステップ）に沿って設定する
   1. アプリの説明
   2. 位置情報の許可（「Appの使用中は許可」＋「正確な位置情報」オン）
   3. **自分のSpotify開発者アプリ**を作り Client ID を入力
   4. Spotifyにログイン
   5. 使い方のヒント（記録を開始してから再生する、クロスフェード設定、道沿い補正）
   - [Spotify Developer Dashboard](https://developer.spotify.com/dashboard) で、Premiumのアカウントでアプリを作成
   - Redirect URI に `soundwalk://spotify-callback` を登録し、Web API を選択
   - Client ID は端末内（UserDefaults）にだけ保存する

### 位置情報の許可

- 求めるのは「使用中の許可」だけ。iOS 17 の `CLBackgroundActivitySession` で、画面を消しても記録が続く
- 記録開始時に許可状態を確かめる（`AppModel.startRecording`）
  - 未確認 → 確認を出して答えを待つ
  - 拒否・制限 → 設定アプリへの案内を出して開始しない
  - 「正確な位置情報」オフ → その記録の間だけ正確な位置情報を使う確認（`requestTemporaryFullAccuracyAuthorization`、キー `RouteRecording`）。断られたら開始しない
- イントロは履歴画面の「使い方をもう一度見る」から見直せる

### Client ID を各ユーザーが用意する理由

Spotify の Development Mode では1つの開発者アプリを使えるのは5人までで、使う人ごとにSpotifyのメールアドレスを許可リストに登録する必要がある。人数制限のない Extended quota は法人のみ・月間25万アクティブユーザー以上が条件。各ユーザーが自分の開発者アプリの所有者になれば、許可リスト登録が不要になり、誰のメールアドレスも預からずに済む。

- 開発者アプリを作ったのと別のSpotifyアカウントでログインすると、APIが403を返す（アプリ内でその旨を表示）
- Development Mode では `/me` がプラン種別（`product`）を返さないため、返らないときはPremium判定をしない

## テスト

```sh
cd Packages/SoundWalkCore
swift test
```

GitHub Actions（`.github/workflows/ci.yml`）で、push のたびに macOS 上で `swift test` と iOS シミュレータ向けのビルド（署名なし）を実行する。テスト件数やビルドの警告・エラーはジョブのアノテーションに出る。

- `PlaybackTrackerTests`: `PlayerSimulator` がSpotifyのプレイヤー（キュー・自然な曲送り・一時停止・シーク・スキップ・クロスフェード・リピート）を再現し、約5秒間隔でスナップショットを取って判定を検証します。ランダムな操作200系列で「記録対象として始まった再生には終端イベントがちょうど1つ」「再生ランが曲の0秒〜最後まで途切れずつながる」ことも確認しています。
- `RoadMatcherTests`: L字の道を±8mの揺れで歩く想定で、道の上に載ること・距離が実際の道の長さに近づくこと・時刻の単調性・立ち止まり・遠回りや別の道を採用しないことを検証します。
- `RouteSlicerTests`: 東へ秒速1.4mで歩く想定の位置サンプルで、端点の補間・一時停止での分割・距離・曲内位置⇔座標の変換・サンプル不足時の扱いを検証します。

## 判定の要点（PlaybackTracker）

| 状況 | 判定方法 |
|---|---|
| 0秒から始まった | 曲の0秒目の推定時刻（取得時刻 − 再生位置）が、直前の観測より後 |
| シークしていない | 再生中は「再生位置 ≈ 取得時刻 − 0秒目の時刻」。ずれが±2秒を超えたらシーク |
| 一時停止 | 再生位置が止まる。一時停止ごとに再生ラン（PlayRun）を区切る |
| 最後まで聴いた | 次の曲の0秒目の時刻が、この曲の推定終了時刻 −（クロスフェード＋2秒）以降 |
| 1曲リピート | 再生位置が0付近に戻った時点で前の周回の完走を判定し、新しい再生を開始 |
| 通信途絶 | 途絶後も位置が連続していれば継続。途絶中に一時停止があった疑いがあり、30秒超なら破棄 |

既知の限界: 2秒未満のシークや、ポーリングの合間（約5秒）に収まる操作は検出できません。

## ルートの切り出し（ProcessingQueue / RouteSlicer）

| タイミング | 処理 |
|---|---|
| 曲の終了時刻より後の位置サンプルが届いた | すぐ処理（通常は完走確定とほぼ同時） |
| 30秒待っても届かない（静止中など） | 手元のサンプルで処理し、終点は最後のサンプルで代用 |
| 記録終了 | 待機中のものを即処理 |
| アプリ起動時 | 取り残された `playing` は破棄、`pending` は処理 |

- 再生ランの開始・終了時刻の座標は前後のサンプルから線形補間。一時停止中に歩いた区間はルートに含めない
- 端点の前後5分以内にサンプルがなければ `failed`（位置情報なし）

## 道沿い補正（RoadMatcher / MapKitLegRouter）

processed になった曲は、まずGPSのままのルートでマップに出し、続けて1件ずつ道沿いに補正する。補正が終わったものからルートが置き換わる。

1. GPSの点を間引いて区切り（曲がり角など）を決める（Douglas–Peucker 20m、区切りの間隔は60〜400m）
2. 区切りの間を MapKit の徒歩経路（MKDirections）に置き換える
3. 次の場合はその区間だけGPSのまま残す
   - 経路が遠回り（直線距離の1.5倍、または+60mを超える）
   - GPSの軌跡と経路が35m以上離れる（別の道）
   - 経路が見つからない・取得に失敗
4. GPSの点を道の上に射影して元の時刻を付け直す。後戻りしないよう単調増加に当てはめるので、立ち止まった時間もピンは止まる
5. 再生ランの開始・終了時刻は変えないので、シークバーとピンの対応はそのまま

- 補正前のルートは `rawRouteData` に残す。設定でオフにするとGPSのままに戻る
- MKDirections は呼びすぎると制限がかかるので、1秒以上空けて1件ずつ呼び、制限時は待って再試行
- 経路検索では、区切りの地点の座標をAppleの地図サービスに送る（設定画面に明記）

## マップ画面

- `processed` になった曲から順に、曲ごとに色分けしたルート（`MapPolyline`）と開始地点のマーカーが現れる
- 再生中の曲はルートを描かず、上部のバナーに「再生中 / 一時停止中」と曲名だけを表示
- ルートかマーカーをタップすると曲詳細シートが開き、その曲が強調・他は薄く表示される
  - シークバーを動かす → その瞬間にいた地点へピンが移動（`PlayRoute.coordinate(atSongMs:)`）
  - 選択中のルートをタップ → シークバーがその地点の曲内位置に移動（`PlayRoute.nearest(to:)`）
  - 一時停止した地点はマップとシークバーの両方に表示
- 左上の切替で「今回の記録 / すべての記録」
- タップの当たり判定はズームに応じて変える（カメラ距離の4%、最低15m）

## Spotifyのブランド表示

[Spotify Design & Branding Guidelines](https://developer.spotify.com/documentation/design) に従い、曲情報を表示する所に提供元の表示とSpotifyへのリンクを置いている（`SpotifyAttribution.swift`）。

- 曲詳細: Spotifyアイコン＋「LISTEN ON SPOTIFY」（Spotifyが入っていなければ「GET SPOTIFY FREE」）
- 再生中バナー・再生履歴: Spotifyアイコン。履歴の各行は長押しで曲を開ける
- ジャケットは加工せず、角丸4pt。省略した曲名は長押しで全文を表示
- **リリース前に**、Spotifyの公式アイコン素材を `SoundWalk/Assets.xcassets` に `SpotifyIcon` という名前で追加する（未追加の間は文字で代用）

## 今後の拡張候補

- Apple Music対応: `MusicSource` に準拠した `AppleMusicSource`（`MPMusicPlayerController.systemMusicPlayer` の通知 → スナップショット）を追加するだけで判定以降はそのまま使える
- 記録の一覧から選んでマップで開く、記録の削除、GPX書き出し
