# Apple Musicの歌詞・動画アートワーク研究

2026-10-26実装。新しい研究用クライアント・設定画面・検証画面は `#if DEBUG` で除外する。初期設定は両機能ともオフ。TestFlightやApp Storeへの公開はこの変更に含まない。

## 使い方

1. Debugビルドを開き、「設定 → 開発者向け → Apple Music研究」へ進む。
2. 「自作の歌詞・動画で表示を試す」で、認証なしに音節同期・行同期・背景ボーカル・動画ループ・一時停止・シークを確認できる。動画スイッチをオフにすると静止画へ戻る。
3. 実通信では使いたい機能をオンにする。動画はAppleの公開Webアプリからクライアント認証を自動取得し、`amp-api.music.apple.com` へ問い合わせる。歌詞は未入力ならMusicKitの認証で試す。`media-user-token` だけを保存すると、自動取得したWebクライアント認証と組み合わせて歌詞のWeb経路を試す。独自のBearerを指定することもできる。**個人のトークンをチャットやソースへ貼らず、端末のSecureFieldへ入力する。** ユーザートークンの自動取得・Cookieの読み取りは行わない。
4. 曲IDを指定して「この曲の取得を試す」を押す。歌詞取得と動画URL取得の成否を個別表示する。取得結果のプレビューは独立した確認用時計で動き、Apple Musicの音声は再生しない。
5. 通常のプレイヤーでは、歌詞を既存の再生時計に同期し、対応アルバムの動画をジャケットに重ねる。歌詞を表示する通常設定もオンにしておく。動画は音楽の再生・一時停止に追従する。

MusicKitが使える場合はアカウントのstorefrontを使い、それ以外は研究画面の地域（初期値 `jp`）を使う。曲名で他の版へ置き換えず、指定曲のアルバム関連だけを参照する。

## 実装

- `ResearchMusicClient`: `syllable-lyrics` → `lyrics`、ローカライズ要求が400なら基本要求へ戻す。動画は曲の `editorialVideo` を先に調べ、なければ関連アルバムを最大2件調べる。関連付けが省略されていれば公開MusicKitで同じ曲のアルバムを解決する。正方形を優先し、縦長は枠に合わせて切り抜く。
- `AppleMusicWebBootstrap`: 公開WebアプリのindexバンドルURLを解析し、公開クライアントJWTの有効期限を確認する。値はメモリだけに保持し、失効前に更新する。個人のアカウント認証は含まない。AppleのWeb構造が変わると失敗するため、その場合は初期化失敗と表示する。
- `AppleMusicResearchPayload`: 応答の必要な部分だけをデコード。曲とアルバムのID、URLのHTTPS・認証情報の不在を確認する。地域・曲IDはリクエストを作る前に検証する。
- `LyricsService`: 既存のTTMLパーサー、音節・背景ボーカル・デュエット・訳の描画を再利用する。研究設定と認証更新でキャッシュを分け、研究中の歌詞結果はディスクへ保存しない。失敗時は既存のLRCLIB等へフォールバックする。
- `MotionArtwork`: 静止画を表示し、AVPlayerLayerの最初のフレームが出たら動画へフェードする。無音のAVQueuePlayer / AVPlayerLooperでHLSまたは動画URLを再生する。準備失敗・15秒のタイムアウトでは静止画を保つ。背景・省電力・「視差効果を減らす」では動画を外す。外部再生・画面スリープの抑止は無効。縦横のプレイヤーに組み込む。
- `ResearchCredentials`: 入力したトークンを1件のKeychain項目として更新し、`WhenUnlockedThisDeviceOnly` で保存。再表示・ログ出力・iCloud同期を行わない。Web通信はCookie/URLキャッシュなしのephemeralセッションとし、認証付き要求のリダイレクトを拒否する。認証情報を含まない公開HTML・JSだけは `music.apple.com` 内のリダイレクトを許可する。

401/403は歌詞・動画別に手動リセットまで止める。429・サーバー障害・通信障害は1分の待ちを設ける。動画URLは6時間、アルバムの動画項目が明示的に空の結果だけは5分、最大64件をメモリ内に覚える。項目の省略・未解決のアルバムは「動画なし」として保存しない。空のTTML・404・400を「この曲に歌詞なし」と断定しない。通信診断には経路・HTTP状態・要求ID・項目の有無だけを残し、認証値や歌詞本文は含めない。認証・設定の変更は進行中の結果を無効にする。

今回追加したWeb認証経路と動画アートワーク取得はDebug専用。従来から存在するMusicKitの `AppleMusicCatalog.lyrics` とアーティストページの `artistMotionVideo` は、そのまま残している。この変更だけで既存アプリの全非公開API経路をReleaseから除去したことにはならない。

ロック画面への動画提供（`MPMediaItemAnimatedArtwork`）、動画のダウンロード・MP4変換、歌詞の外部送信は実装していない。

## 検証

```sh
swift test --package-path Packages/SoundWalkCore
xcodegen generate
xcodebuild -project SoundWalk.xcodeproj -scheme SoundWalk -configuration Debug \
  -destination 'platform=iOS Simulator,id=<UDID>' build
xcrun simctl launch <UDID> com.ryotahamaguchi.soundwalk --music-research
```

`--music-research` はDebug専用で研究画面を直接開く。オンボーディング完了状態やアカウントを変更せず検証するためのもの。サンプル動画は自作の無音4秒ループで、`swift scripts/make-research-motion.swift` で再生成できる。TTMLの歌詞も自作の説明用素材。

`--music-research-song 1752992582` を付けると、そのIDを検証欄へ入力した状態で開ける。ネットワーク要求は「この曲の取得を試す」を押して開始する。

2026-10-26の追加確認では、曲 `1752992582`（a子「LAZY」）のカタログ応答は `hasLyrics: true`、関連アルバム `1752992571`（GENE）のWeb経路の応答には正方形・縦長の動画URLがあった。ユーザー認証なしのWeb `syllable-lyrics` は404だった。従来の「TTMLなし」「動画なし」表示だけでは、素材の不在と経路の権限制限を区別できていなかった。修正後は同じ曲IDから、シミュレータ上で動画URLの取得・HLSの無音再生・一時停止を確認した。動画には保存済みの歌詞用Bearerを流用せず、常に自動取得した公開クライアント認証を使う。

Coreの応答解析・URL構築・Web初期化解析と既存TTMLを含む131テストが通過。Debug/Releaseのビルド、シミュレータで自作素材と「GENE」の動画表示を確認した。**有効なApple Musicユーザー認証によるTTMLの実通信成功、実機での音楽再生への影響・省電力動作は別途確認が必要。** URL取得の成功表示は、動画のデコード・再生成功を意味しない。

## 参考にした一次資料

- [MusanovaKit](https://github.com/rryam/MusanovaKit): 歌詞エンドポイントと特権トークンの制約。
- [applemusic-private / catalog.py](https://github.com/anselmoshim/applemusic-private/blob/main/applemusic_private/catalog.py): Web側の認証経路とTTML要求。コードのコピーや依存追加は行っていない。
- [tryliner/desktop #159](https://github.com/tryliner/desktop/issues/159): 曲からアルバムを解決して `editorialVideo.motionDetailSquare.video` を探す構成。
- [NopXx / lib/artwork.js](https://github.com/NopXx/apple-music-artwork-search/blob/main/lib/artwork.js): 公開Webアプリのクライアント認証を読み取る方式。実装のコピーやトークンのハードコードは行わない。
- [Apple: AVPlayerLooper](https://developer.apple.com/documentation/avfoundation/avplayerlooper): ループ再生。

非公開エンドポイントの通信成功・権限・応答形式は保証されない。利用する歌詞・映像の権利と取得元の条件は、公開する前に個別に確認する。
