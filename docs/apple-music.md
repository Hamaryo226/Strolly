# Apple Music

再生状態の読み方、アプリの中での再生、カタログ・歌詞・ミュージックのページ、Apple Music だけの機能。

## Apple Music

曲の再生状態・曲の情報・アプリの中での再生は、すべて Apple Music（MusicKit と iPhone の「ミュージック」アプリ）で行う。以前の版は Spotify にも対応していたが、Spotify の仕組みはすべて外した（端末に残ったログイン情報（Keychain）と設定は起動時に消す。`AppModel.removeSpotifyLeftovers`）。以前 Spotify で記録した曲は記録として残るが、ID が Apple Music のカタログの形（数字だけ）ではないので、ミュージックで開くリンク・アルバムやアーティストのページ・Apple Music の歌詞は使えない（`MusicLinks.isCatalogID`）。

- **再生状態**（`AppleMusicSource` → `AppleMusicCatalog.snapshot`）: アプリの中のプレイヤー（`ApplicationMusicPlayer`）を2秒ごとに iPhone の中で読む（通信は要らず、再生位置もずれない）。ミュージックアプリの再生とは切り離していて、ミュージックアプリで鳴っている曲は読まず、操作もしない（記録もしない）。曲の ID はカタログの ID、ライブラリだけの曲は MusicKit のライブラリの ID
- **歌詞・進み具合の位置**（`AppleMusicCatalog.livePositionMs`）: 2秒ごとの読み取りから時計で進めず、プレイヤーから直に読む（問い合わせは0.25秒に1回、その間は時計で進める）。歌詞を遅らせる分は、音の出口の遅れ（`AVAudioSession.outputLatency`。上限 300ms）
- **ジャケット・アルバム・アーティスト**（`AppleMusicCatalog`）: MusicKit のカタログから読み、アルバムのページ・アーティストのページの形（`MusicAlbum`・`ArtistPageContent` など。`MusicModels.swift`）にする。カタログを読めない（MusicKit を使えない・ライブラリだけの曲）ときは、ミュージックアプリが持っているジャケットを書き出して使う
- **アプリの中での再生**: アルバムやトップソングの曲から再生・シャッフルすると、アプリの中のプレイヤーで鳴らす（`ApplicationMusicPlayer.Queue`。Apple Music のメンバーシップが要る。`MusicSubscription.canPlayCatalogContent`）。画面を消しても鳴り続けるよう、バックグラウンドの音声（`UIBackgroundModes` の `audio`）を使う。このアプリが音声を有効にするとき（プレイヤーの音量の表示・アーティストの映像）は、必ず「再生」の種類で「一緒に鳴らす」設定（`.playback`・`.mixWithOthers`。`PlaybackAudioSession`）にしてから有効にする。既定の設定のまま有効にすると、アプリの中のプレイヤーが止まる（実機で確かめた）。以前の「周りの音」（`.ambient`）は裏で鳴らせない種類で、裏で再生中に低電力モードへ切り替えると再生が止まっていた。音の仕組みのやり直し・割り込み・低電力モードの切り替えは移動ログ（`AppEventLog`）に残し、やり直されたときは設定をかけ直して止まった曲を続ける。「次に再生」の一覧も読め、曲をタップするとその曲まで送る。アルバム・プレイリストのページの曲の「…」は、ミュージックアプリと同じ中身（いちばん上に追加・お気に入り・共有、その下にプレイリストに追加・次に再生・あとに再生・ステーションを作成・クレジットを表示。`TrackMenuItems`・`AppleMusicTrackActions.swift`）。お気に入りは Apple Music API の評価（`me/ratings/songs`。1 がお気に入り）で付け外しし、ページを開いたときにまとめて読む。「おすすめを減らす」は公開の仕組みがないので出さない。曲をタップして鳴らし始めている間は、その曲の行にだけ読み込み中を出す（上の再生のボタンは薄くしない）。アプリが止まっていた間の曲は補えない（聴いた時刻の分かる履歴がない）
- **Apple Music だけの機能**: (1) 街のチャート（`AppleMusicCityCharts.swift`。`MusicCatalogChartsRequest` の `.cityTop`。「トップ25：東京」などのプレイリストの名前から街を取り出し、地図で位置を調べて（端末に覚える）、iOS が最後に取った位置からいちばん近い街を先頭に。150km 以内なら「いまいる街のチャート」。ホームの大きなカードの下と新着に出す）。(2) Dolby Atmos・ロスレスの印（`AudioBadge`。アルバムは `audioVariants` を同じ問い合わせで読み、種類と年の下に。プレイヤーは今鳴っている形式 `MusicPlayer.State.audioVariant` を時間の真ん中に）。(3) ライブラジオ（ラジオのページのライブラジオを鳴らしている間は、曲ではないので記録せず、再生中のバーに名前と「ライブ」・一時停止のボタンを出す。`LiveRadioState`）。(4) SharePlay で一緒に聴く（`ListenTogether`。プレイヤーの「…」から。FaceTime 中に使う。MusicKit のプレイヤーにはそろえる仕組みがないので、始めた人が曲・位置・再生中かを変わったときと10秒ごとに送り、ほかの人はそれぞれの Apple Music で同じ曲を鳴らして2秒より大きいずれを合わせる。`com.apple.developer.group-session` の権限）。動くジャケット（`editorialVideo`）は他社のアプリには返らないので使えない
- **アルバム・アーティストのページの読み込み**: アルバムは曲とアーティストも、アーティストは人気の曲と作品も、曲はアルバムとアーティストも、1回の問い合わせでまとめて読む（`MusicCatalogResourceRequest.properties`。曲からアルバムのページへは4回 → 2回）。曲のアルバムの ID も覚えておく。開きそうなページは先に読んでおく（プレイヤーで鳴っている曲のアルバムとアーティスト、アルバムのページのアーティスト、アーティストのページの作品の初めの6つ、ミュージックのタブの段ごとの初めの3つと検索のトップ結果）。読んでいる途中のページを開いたときは、同じ読み込みを待つ（2回読まない）
- **認証**: Apple Music にはアプリごとのログインはなく、「ミュージックへのアクセス」の許可（`MusicAuthorization`）と、iPhone でサインインしている Apple Account のメンバーシップで使う。設定の「Apple Music」にメンバーシップの有無を出し、未登録なら登録の画面（`musicSubscriptionOffer`）を出せる。MusicKit のエラーは、何をすればよいか分かる文にする（`AppleMusicError.message`。開発者トークンを取れない＝App ID で MusicKit がオフ、など）。開発者向けのページの「Apple Musicのカタログを確かめる」で、MusicKit が使えるかとメンバーシップの有無を確かめられる（シミュレータでは開発者トークンを取れないので、実機で確かめる）
- **歌詞**（`AppleMusicWebClient` → `LyricsService` → `TTMLLyrics`）: Apple MusicからTTMLを取得する。公開クライアント認証は自動取得し、保存済みmedia-user-tokenを組み合わせる。任意Bearerの指定と、未保存時のMusicKit経路にも対応する。音節・行時刻、背景ボーカル、デュエット、訳・読みを保持して描画する。外部の歌詞配信元へのフォールバックはない。設定と認証の詳細は [歌詞・動画と認証](apple-music-authentication.md) を参照。
- **アプリの中で鳴っている曲のジャケット**（`AppleMusicCatalog.inAppTrackInfo`）: 並びの中の曲（`ApplicationMusicPlayer.queue.currentEntry`）のジャケットは musicKit:// の URL で、`AsyncImage` では描けない。カタログの曲を読み直して https の URL にする（ライブラリだけの曲は、曲名とアーティスト名でカタログを探す）。直す前のビルドで記録した曲は、Apple Music を使い始めたときに直す（`AppModel.repairAppleMusicArtwork`）
- **アーティストの短い映像**（`AppleMusicCatalog.artistMotionVideo`）: アーティストの `extend=editorialVideo` の映像（`motionArtistSquare1x1`、なければ 16:9 の版。HLS）を、アーティストのページの上の写真に重ねて、音を出さずに繰り返し流す（`LoopingVideo`。`AVPlayerLooper`）。**ただし、ふつうの MusicKit の開発者トークンでは `editorialVideo` が返らない**（2026年10月に実機で確かめた。アーティスト・アルバムとも、`extend` の書き方を変えても返らない。動くジャケットも同じ）。返るようになれば流れる。最初の絵が出るまでは写真のまま、出たら溶かして切り替える。視差効果を減らす設定・低電力モードのときは写真のまま。ほかのアプリの再生を止めないよう、音声は「一緒に鳴らす」設定（`.playback`・`.mixWithOthers`）
- **ミュージックのページ**（`MusicHomeView`・`PlaylistPage`・`AppleMusicHome.swift`）: ホームの右のページに、ミュージックアプリのホームと同じページを出す。「最近再生した項目」（`MusicRecentlyPlayedContainerRequest`）・あなたへのおすすめ（`MusicPersonalRecommendationsRequest`。上の段と半分以上重なる段は出さない）・ライブラリのプレイリスト（`MusicLibraryRequest<Playlist>`）を横に送れる並びで出す。上の検索欄でカタログを探す（曲・アーティスト・アルバム・プレイリスト。打つのが止まって 0.35 秒後）。アルバム・アーティストは既存のページへ、プレイリストはプレイリストのページ（`MusicRoute.playlist`）へ移り、曲・ステーションはその場で再生する。どれもアプリの中のプレイヤーで鳴らす。ライブラリの項目の画像は musicKit:// の URL なので、MusicKit の `ArtworkImage` で描く（`MusicArtwork`）。おすすめの見出しを日本語で受け取るため、アプリの言語を日本語にしている（`developmentLanguage: ja`・`CFBundleLocalizations`）
- **許可**: 「ミュージックへのアクセス」（`NSAppleMusicUsageDescription`。`MusicAuthorization`）。許可されるまでは地図の代わりに許可の画面を出す
- **提供元の表示**: Apple Music Identity Guidelines に従い、Apple の公式の Apple Music のアイコン（`AppleMusicIcon`・`AppleMusicIconSmall`・`AppleMusicIconMono`）と「ミュージックで開く」（`AppleMusicAttribution.swift`。`AppleMusicMark`・`AppleMusicLink`）
- **MusicKit を使うには**: Apple Developer の Identifiers で、この App ID の App Services の「MusicKit」をオンにしておく（オフのままだとカタログを読めず、ジャケットはミュージックアプリの画像、アルバム・アーティストのページは開けない）

## Apple Music の表示

[Apple Music Identity Guidelines](https://marketing.services.apple/apple-music-identity-guidelines) に従い、曲情報を表示する所に Apple の公式の Apple Music のアイコンと「ミュージックで開く」を置いている（`AppleMusicAttribution.swift`）。アイコンは形・色を変えず、影も付けない。

- 曲詳細: Apple Music のアイコンだけ。タップするとミュージックでその曲を開く（`AppleMusicLink`）
- 再生履歴（設定画面の「再生履歴」から開く別ページ）: 右上に Apple Music のアイコン。各行は長押しで曲を開ける
- 再生中バナー: 「再生中」の横に、文字と同じ大きさ・色の白黒のアイコン（`AppleMusicMark(style: .inline)`）
- 地図上の吹き出し: ジャケットのみ
- ジャケットは加工せず、角丸4pt（`ArtworkStyle.cornerRadius`）。省略した曲名は長押しで全文を表示
- 小さく出すとき（40pt 未満）は、小さい大きさ向けに描かれた版（`AppleMusicIconSmall`）を使う
