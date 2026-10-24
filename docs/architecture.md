# 構成とデータの流れ

フォルダごとの役割、記録が地図に出るまでの流れ、軽く動かすための工夫。

## 構成

```
Packages/SoundWalkCore/        UIに依存しない判定ロジック（swift test で検証）
  PlaybackModels.swift         TrackInfo / PlaybackSnapshot / PlayRun / CompletedPlay / MusicSource
  PlaybackTracker.swift        完走判定の状態機械
  RouteModels.swift            GeoPoint / PlayRoute（曲内位置⇔座標の変換）
  RouteSlicer.swift            再生ランの時間帯のルートを位置サンプルから切り出す
  RoadMatcher.swift            ルートを道に沿って補正（経路検索は LegRouter で差し替え可能）
  TransitMatcher.swift         電車の区間を見分けて線路に合わせる
  TTMLLyrics.swift ほか        歌詞の読み取り・音節の時刻
  GPXWriter.swift              ルートを GPX にする
SoundWalk/
  App/                         エントリポイント、ミュージックへのアクセスの状態（AppModel）
  Models/                      SwiftData（RecordingSession / LocationSample / PlaybackSnapshotRecord / TrackPlayRecord）
  AppleMusic/                  AppleMusicSource（再生状態を2秒ごとに iPhone の中で読む）・AppleMusicCatalog（MusicKit）・ホームと検索
  Location/                    LocationRecorder（バックグラウンド連続取得）、MotionHistory（歩数と動きの種類をあとから読む）
  Recording/                   RecordingCoordinator（位置＋再生→判定→保存）、ProcessingQueue（ルート切り出し）
  Views/                       MapScreen（メイン）・PlayDetailSheet（シークバー連動）・HistoryView（判定結果一覧・設定）
  Records/                     記録の一覧・ルートの再生・週の振り返り・場所の思い出・ウィジェットへの受け渡し・Siri と Spotlight
  SharePlay/                   SharePlay で一緒に聴く
  Lyrics/                      歌詞（Apple Music の TTML・LRCLIB）と、その表示
  Debug/                       開発者向けのページ・移動ログ・電池の記録（MetricKit）
Shared/                        アプリとウィジェットで共通（受け渡すデータ・再生のボタン）
Widgets/                       ホーム画面・ロック画面のウィジェット（FootnoteWidgets）
docs/                          この説明（README から分けたもの）
```

## データの流れ

```
LocationRecorder ──────────────→ LocationSample
AppleMusicSource → PlaybackTracker → TrackPlayRecord (playing → pending / discarded)
                                        ↓ enqueue
                    ProcessingQueue + RouteSlicer → processed（PlayRoute保存）/ failed → Map
```

## 処理の軽さ

- 「今日」と「すべて」の切り替え: 全部の曲のルートのデコードと地図に描く線への変換は、地図を開いたとき・記録が増えたときに、画面の動きと別の所でまとめて済ませておく（`RouteCache.warm`。道沿い補正で変わった曲だけ作り直す）。切り替えたら1コマ待ってから（つまみが動き出してから）地図の中身を入れ替え、入れ替えはアニメーションさせない（曲の線と吹き出しが多いと、その場でのデコードと入れ替えのアニメーションで一瞬止まっていた）

- 道沿い補正・線路への補正（間引き・射影・線路の最短の道のり）は、画面の動きを止めないよう別の所（`Task.detached`）で計算する
- 地図の曲のルートは、道沿い補正の時刻が変わったものだけデコードし直す（`RouteCache`）。描く線の座標も先に作っておき、曲どうしの比べ合いは番号・補正の時刻・色だけで行う
- 地図を動かしている間の吹き出しのまとめ直しは1秒に30回まで、止まったときに必ずもう一度。カメラの高さは画面の描き直しを起こさない入れ物に置く
- ジャケットは出す大きさに縮めて覚えておく（`ArtworkCache`）。Apple Music のジャケットの URL（…/600x600bb.jpg）は出す大きさの段（96〜1200px）の URL に書き換えて読み、ImageIO で縮めて開いた形でメモリ（NSCache）と端末のキャッシュに残す。覚えていればその場で出すので、吹き出しをまとめ直して作り直しても読み直さず、ちらつかない。同じ画像を同時に頼まれても読むのは1回。吹き出しの影は全体を1枚にまとめてから付ける。曲の線は1.5m、今日の軌跡は2mより線からずれない点を省いて描く（`LineSimplifier`。軌跡は位置が来るたびに伸びていく最後の線だけ作り直す）
- iOS 27 の地図の帯を消す見張り（毎フレーム）は iOS 27 だけで動かし、地図全体を探すのは0.5秒ごと
- プレイヤーの背景は小さい画像にぼかしをかけて1枚にまとめ、引き伸ばして回す（回す動きは描画の仕組みに任せ、毎フレーム描き直さない）
