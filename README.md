# store_cli

Google Play と App Store Connect の掲載情報・リリースノート・審査提出を、リポジトリの `store/` にあるファイルから管理するCLI。
fastlane の代わりに、使う機能だけを Dart で書いたもの。

- **既定は dry-run**(差分と検査結果を表示するだけ)。`--apply` を付けたときだけ書き込む
- 字数・画像の検査は API を叩く前に行い、違反があれば何も送らずに止まる
- コードにアプリ固有の値は無い。パッケージ名・バンドルID・サービスアカウント・言語は、使う側の `store/store.yaml` から読む
- **CI からは反映しない**。ストアへ書き込むコマンドは利用者のターミナルで実行する

## インストール

使う側のリポジトリの `mise.toml` で版を固定する(macOS arm64 のみ)。

```toml
[tools]
"github:levain-labs/store_cli" = "1.0.0"
```

`mise install` のあと `store --help` で使える。

## 使う側に置くもの

```
store/
├─ store.yaml                      # アプリ固有の値(下記)。CLI が store/ を見つける目印でもある
├─ .env.store                      # App Store Connect の鍵の 1Password 参照(op://…)だけ
├─ play/<language>/
│  ├─ title.txt                    # アプリ名(30字)
│  ├─ short_description.txt        # 簡単な説明(80字)
│  ├─ full_description.txt         # 詳しい説明(4000字)
│  └─ images/
│     ├─ icon.png                  # 512×512
│     ├─ featureGraphic.png        # 1024×500
│     └─ phoneScreenshots/01.png … # ファイル名順に並ぶ(8枚まで)
├─ asc/<locale>/
│  ├─ name.txt                     # 名前(30字)            ┐アプリ単位
│  ├─ subtitle.txt                 # サブタイトル(30字)     │
│  ├─ privacy_url.txt              # プライバシーポリシーURL ┘
│  ├─ description.txt              # 説明(4000字)          ┐バージョン単位
│  ├─ keywords.txt                 # キーワード(カンマ区切り100字)
│  ├─ support_url.txt / marketing_url.txt                  ┘
│  ├─ promotional_text.txt         # プロモーションテキスト(170字。いつでも変えられる)
│  └─ screenshots/APP_IPHONE_67/01.png …  # ディレクトリ名=ASCの画面サイズ種別(10枚まで)
└─ release-notes/[<言語>/]<バージョン名>.txt # 例 1.0.1.txt。両ストア共通(Playの上限500字に合わせる)。下の「複数の言語」
```

```yaml
# store/store.yaml
play:
  package_name: com.example.app          # applicationId
  language: ja-JP                        # store/play/<language>/ のディレクトリ名
  service_account: play-publisher@<project>.iam.gserviceaccount.com  # なりすます相手
asc:
  bundle_id: com.example.app
  locale: ja                             # store/asc/<locale>/ のディレクトリ名
```

### 複数の言語

`language` / `locale` の代わりに `languages` / `locales` をリストで書く(どちらか一方だけ)。先頭が既定の言語。

```yaml
play:
  languages: [ja-JP, en-US]   # store/play/ja-JP/ と store/play/en-US/
asc:
  locales: [ja, en-US]        # store/asc/ja/ と store/asc/en-US/
```

- `pull` / `push` は全言語をまとめて扱う。検査で1つでも違反があれば、どの言語にも何も送らない(違反の表示には言語が付く)
- Play の `push` は全言語を1つの編集(edit)に積んで一度に確定する。ASC の `push` は全言語を比べ終えてから書き込むので、ストアに無いロケールがあれば何も書かずに止まる
- リリースノートは言語ごとに1ファイル。`submit` は全言語を1回で送り、1言語でも無ければ止まる(一部の言語だけ出さない)。言語ごとに次の順で探す:
  1. `release-notes/<言語コード>/<バージョン名>.txt`(例 `en-US/1.0.1.txt`)
  2. `release-notes/<主言語>/<バージョン名>.txt`(`-` より前。例 `en/1.0.1.txt`)。Play の `ja-JP` と ASC の `ja` のように書き方が違っても1ファイルで済む
  3. 先頭の言語だけ `release-notes/<バージョン名>.txt`(1言語で使っていたときの置き方)

```sh
# store/.env.store
ASC_KEY_ID="op://<vault>/<item>/key id"
ASC_ISSUER_ID="op://<vault>/<item>/issuer id"
ASC_PRIVATE_KEY="op://<vault>/<item>/key.p8"
```

- `store/` はカレントディレクトリから上へたどって `store/store.yaml` を探す。別の場所なら `--store-dir`
- 知らないキーや抜けは起動時に止まる(書き間違いが既定値に落ちない)
- 1ファイル1項目のプレーンテキスト。末尾の改行は無視される
- **ファイルが無い項目は管理しない**(ストアの値に触らない)。値を空にしたいときは空のファイルを置く

## 使い方

```sh
# 最初の1回: ストアの現状を取り込む
store play pull
op run --env-file=store/.env.store -- store asc pull

# 掲載情報を直して反映する
store play push                  # dry-run。Play側の検査(edits.validate)まで通す
store play push --apply
op run --env-file=store/.env.store -- store asc push
op run --env-file=store/.env.store -- store asc push --apply

# ビルドを上げる(リリーススクリプトから呼ぶ想定)
store play upload --aab app-release.aab --version 1.0.1 --version-code 12 --apply   # 内部テストへ
op run --env-file=store/.env.store -- store asc upload --ipa app.ipa --version 1.0.1 --build 12 --apply

# 審査に出す
store play submit --version 1.0.1 --version-code 12 --apply          # 本番トラックへ下書き
store play submit --version 1.0.1 --version-code 12 --apply --send   # 審査へ送る
op run --env-file=store/.env.store -- store asc submit --version 1.0.1 --build 12 --apply
```

審査を通ったあとの公開は、ストアで違う。

- **App Store Connect**: 手動。App Store Connect で公開する(CLI は常に手動公開で提出する)
- **Google Play**: 自動。Play Console の「管理対象の公開」をオンにしているときだけ手動になる

### 段階的な公開

アップデートを一部の利用者から順に届ける。初めて公開するバージョンには両ストアとも使えない。

```sh
# Google Play: 10% から始めて、様子を見ながら広げる
store play submit --version 1.0.1 --version-code 12 --rollout 10                  # dry-run。割合も Play 側の検査に通す
store play submit --version 1.0.1 --version-code 12 --rollout 10 --apply --send   # 下書きには割合を付けられないので --send が要る
store play rollout                        # 今の状態を表示する
store play rollout --percent 50 --apply   # 割合を変える(停止中なら再開する)
store play rollout --pause --apply        # 停止する
store play rollout --resume --apply       # 停止したときの割合で再開する
store play rollout --complete --apply     # 全員に公開する

# App Store Connect: 提出のときに有効にする。手動で公開した時点から始まる
op run --env-file=store/.env.store -- store asc submit --version 1.0.1 --build 12 --phased --apply
op run --env-file=store/.env.store -- store asc rollout                      # 公開中のバージョンの状態を表示する
op run --env-file=store/.env.store -- store asc rollout --pause --apply      # --resume / --complete も同じ
```

| | Google Play | App Store |
|---|---|---|
| 割合 | 自分で決める(0より大きく100未満。小数も可) | Apple が決める(1日目から順に 1・2・5・10・20・50・100%) |
| 進み方 | `--percent` を実行するまで変わらない | 7日間で自動的に進む |
| 対象 | 選ばれた割合の利用者 | 自動アップデートをオンにしている利用者。手動なら誰でもいつでもダウンロードできる |
| 停止 | `--resume` か `--percent` で再開する | 合計30日まで(回数の制限なし) |

`rollout` も既定は dry-run。すでに指定した状態なら、何も書き込まずに成功で終わる。

## 認証の準備(アプリごとではなく開発者アカウントごとに1回)

- **App Store Connect**: 「ユーザとアクセス」→「統合」→「App Store Connect API」でチームキー(アクセス: App Manager)を発行し、Key ID・Issuer ID と `AuthKey_<KeyID>.p8` を 1Password の1項目に保存する。チームキーなので同じチームの全アプリで使える
- **Google Play**: 鍵ファイルは使わない。サービスアカウントを作り(JSONキーは発行しない)、自分に `roles/iam.serviceAccountTokenCreator` を付け、Play Console の「ユーザーと権限」に招待する。以後は `gcloud auth login` 済みなら、CLI が `gcloud auth print-access-token --impersonate-service-account=…` でトークンを得る

## 地雷

1. `pull` は画像を取り込まない。ストアが返す画像は再圧縮されていて元ファイルと一致しないため。画像は PNG の元ファイルを `store/` に置く
2. App Store Connect のバージョン単位の項目とスクリーンショットは、**審査に出していないバージョン**があるときしか書けない(プロモーションテキストを除く)。無いときは dry-run が「今は反映できません」と知らせる
3. 初めて公開するバージョンには App Store Connect がリリースノートを受け付けないので、`asc submit` は自動で付けない
4. 本番公開前のアプリでは、サービスアカウントに Play Console の「Edit and delete draft apps」が無いと、`pull` は通るのに掲載情報の書き込みだけが 403 になる
5. App Store Connect は文字によって 409 で拒否する(プロモーションテキストの「→」で確認)。見つけたら `lib/domain/limits.dart` の `ascRejectedCharacters` に足す
6. Google Play はアルファ付きの PNG を受け付けない(CLI の検査が弾く)
7. App Store Connect の言語データ(ロケール)は CLI が作らない。`locales` に足す前に、App Store Connect でその言語を追加しておく(無いと `push` が何も書かずに止まる)。Play は `push` で新しい言語の掲載情報が作られる
8. 段階的な公開を停止しても、受け取り済みの利用者は前のバージョンに戻らない。直したバージョンを新しく出す
9. Google Play で段階的な公開の途中に次のバージョンを `play submit --send` すると、途中のリリースは新しいものに置き換わる(下書きを作るだけなら残る)。dry-run が、残すリリースと置き換えるリリースを表示する。段階的な公開の途中の versionCode をもう一度 `play submit` すると止まるので、`play rollout` で変える。全員に公開済みの versionCode も、下書きや段階的な公開としては出し直せない
10. `play rollout --complete` のあとは操作できる段階的な公開が無くなるので、もう一度実行するとエラーで止まる(エラーに本番トラックの今の状態が出る)

## 開発

```sh
mise install
dart pub get
dart format .
dart analyze --fatal-infos
dart test
dart run bin/store.dart --help   # ビルドせずに動かす
```

- 判断は `lib/domain/` の純関数に置き、`test/domain/` で固定する。HTTP・ファイル・プロセスは薄い境界(`lib/play/`・`lib/asc/`・`lib/store_files.dart`)に閉じる
- 依存は完全固定(キャレットを使わない)

## リリース

1. `pubspec.yaml` の `version` を上げるコミットを main に入れる
2. `git tag v<version> && git push origin v<version>`
3. `release.yaml` が macOS arm64 の実行ファイルを作って GitHub Release に添付する
4. 使う側の `mise.toml` の版を上げる

## ライセンス

MIT
