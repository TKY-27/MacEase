<div align="center">

<img src="docs/images/app-icon.png" width="112" alt="MacEase のアプリアイコン">

# MacEase

**[English](README.md) | 日本語 | [简体中文](README.zh-CN.md)**

**右クリックで完結。**

ファイルの変換・圧縮・編集はすべて Mac 上で行います。Apple Silicon 搭載の Mac（macOS 26 以降）に対応しています。

</div>

---

Finder でファイルやフォルダを右クリックし、**MacEase** から操作を選びます。変換や圧縮のためにファイルを別のアプリに読み込んだり、外部サービスにアップロードしたりする必要はありません。初期設定では、元のファイルを残して同じフォルダに新しいファイルを保存します。

画像・動画・オーディオの変換、圧縮、編集では、位置情報やタイトル、カバーアートなどの埋め込み情報を引き継ぎません。上書きする場合も同じです。これらの情報が必要なときは、元のファイルを残してください。

Finder を開いたり、Finder に切り替えたりすると、表示中の MacEase ウインドウが現在の操作スペースに移ります。yt-dlp などの操作中に別のアプリに移り、Finder に戻ると、直前に使っていた MacEase ウインドウで入力を続けられます。MacEase から Finder を直接クリックした場合や、右クリックでメニューを開いた場合は Finder が手前に残ります。

ストレージバーは初期設定でオンです。Finder の **表示 > ステータスバーを表示** を選ぶと、ウインドウ下部に空き容量・総容量と、選択したファイルの合計サイズが表示されます。バーの表示には「アクセシビリティ」、選択情報の取得には Finder の「オートメーション」権限が必要です。フォルダやサイズ不明の項目を含む場合、選択情報は件数のみ表示します。

ファイルを 2 回続けて右クリックすると MacEase メニューが開き、右ボタンを長押しすると円形メニューが開きます。どちらも初期設定はオンで、アクセシビリティと Finder のオートメーションの許可が必要です。ほかのアプリと操作が重なる場合は、**設定 > Finderウインドウ** で個別にオフにするか、⌥ Option 付きに変更できます。**配置を変更して試す…** でファイルの種類ごとに 6 方向の操作を割り当てられます。

<div align="center">
<table>
<tr>
<td align="center" width="50%">
<strong>右クリックを 2 回</strong><br>
<img src="docs/images/finder-double-click.png" width="330" alt="Finder で 2 回続けて右クリックすると開く MacEase メニュー">
</td>
<td align="center" width="50%">
<strong>右ボタンを長押し</strong><br>
<img src="docs/images/finder-radial.gif" width="330" alt="Finder で右ボタンを長押しすると円形メニューが開く様子">
</td>
</tr>
</table>
</div>

iCloud Drive と同期中の「書類」や「デスクトップ」で通常の右クリックメニューに MacEase が出ないときも、Finder を手前にしてこの 2 つの操作を使えます。アイコン表示やリスト表示の余白では開いているフォルダ、デスクトップの余白では「デスクトップ」フォルダが対象になります。

Finder でファイルを選び、メニューバーの MacEase から **クイック検索…** を開くと、形式やサイズ、保存したワークフローで操作を探せます。配布版では **システム設定 > キーボード > キーボードショートカット > サービス** の **MacEase…** に好きなキーを割り当てられます。画像・動画の書き出しや種類別の整理と連番は **設定 > ワークフロー** に保存できます。画像や動画の圧縮サイズを指定するときは **プレビュー…** で仕上がりを比較できます。

別のファイルに同じ処理をするには、Finder で対象を選び、メニューバーの履歴から **Finderで選択した項目に同じ操作を実行…** を選びます。再実行できるのは MacEase の起動後に完了した対応操作です。別の Mac にメニュー配置やプリセットを移すには **設定 > 詳細 > 設定の移行** を使います。アクセス権や履歴は移りません。

変換や圧縮の実行中も Finder で作業を続けられます。進捗を見るには、メニューバーの MacEase から **アクティビティを表示** を選びます。自動で開くのは、エラーが起きたときや確認が必要なときだけです。成功した処理はすぐに一覧から消えます。取り消すには、メニューバーから対象の操作を選び、**取り消す** をクリックします。

ダウンロードは、ダウンロード画面とアクティビティのどちらからでも再試行できます。元の行に進捗が表示され、完了すると **Finderで表示** を選べます。編集内容の保存に失敗したときは、原因を解消して同じウィンドウで保存し直すと、アクティビティからエラーが消えます。

<div align="center">
<table>
<tr>
<td align="center" width="40%">
<img src="docs/images/convert-ja.png" width="270" alt="Finder で PNG 画像を右クリックし、MacEase の「変換」で JPEG を選択">
</td>
<td align="center" width="60%">
<img src="docs/images/compress-ja.png" width="410" alt="13.4 MB の画像の目標サイズを 5 MB に設定">
</td>
</tr>
</table>
</div>

## 使用例

- **写真や画面収録を圧縮する**　**圧縮** から **Discord** や **X** を選びます。添付先の上限が 5 MB なら、**圧縮 ▸ カスタムサイズ…** に `5` と入力します。
- **PNG 画像を JPEG に変換する**　画像を選んで **変換 ▸ JPEG** をクリックします。複数の画像を選ぶと、それぞれを別の JPEG ファイルとして保存します。
- **Office の書類をオフラインで変換する**　PPTX・DOCX・XLSX をまとめて選び、**変換 ▸ PDF** をクリックすると、元のファイルの隣にそれぞれ PDF を保存します。PowerPoint と Word は PNG・JPEG・SVG・Markdown・HTML・TXT にも、Excel はシートごとに CSV・TSV にも変換できます。
- **共有前に写真や動画を編集する**　写真に写った住所を隠すには、**写真を編集…** で `X` キーを押し、**塗りつぶし** を選んで住所を囲みます。HDR 写真に墨消しをすると、別の SDR 画像として保存されます。**動画を編集…** では不要な場面や無音部分を削除できます。
- **フォルダを整理する**　**分析…** で容量の内訳を確認し、**重複ファイルを削除…** で内容が完全に一致するファイルを探します。同じ内容のファイルは必ず 1 つ以上残ります。**空のフォルダを削除…** では、対象を確認してからゴミ箱に移せます。**整理…** では、Apple Intelligence が提案する仕分け先を移動前に確認できます。
- **選択したフォルダに `cd` で移動する**　フォルダを右クリックし、**MacEase ▸ パスをコピー** を選びます。ターミナルで `cd` と半角スペースを入力し、パスを貼り付けて Return キーを押します。空白などを含むパスには必要な引用符が付きます。
- **ファイル名を連番にする**　Finder でフォルダを開き、余白を右クリックして **MacEase ▸ 名前を一括変更…** を選びます。種類や拡張子で絞り込んで並べ替え、**1, 2, 3**、**a, b, c**、**A, B, C** のいずれかを選んでプレビューを確認します。複数のフォルダを選んで右クリックすると、フォルダ自体の名前を変更できます。連番を付けるには APFS ボリュームを使ってください。exFAT と FAT32 では利用できません。
- **CSV や ZIP の中身を確認する**　**Finderプレビューを表示** をオンにすると、Finder ウインドウの横で CSV を列ごとに並べ替えたり、ZIP を展開せずに中身を確認したりできます。外側の端をドラッグすると幅を変更できます。左右に空きがないときはタブをクリックして開きます。別のアプリに移った後は、メニューバーの MacEase から **Finderプレビュー** を選ぶと再表示できます。
- **動画のオーディオを再圧縮せずに取り出す**　動画を右クリックし、**オーディオを抽出 > 元のオーディオをそのまま抽出** を選びます。MP3 が必要なときは **設定 > オーディオ** で音質を指定できます。初期値は MP3 が 320 kbps、AAC と Vorbis が 256 kbps、Opus が 192 kbps です。保存済みの設定は変わりません。
- **複数の動画をまとめて保存する**　保存先のフォルダを右クリックし、**yt-dlp…** で公開 URL をスペースまたは改行で区切って貼り付けます。1件ずつ Enter で追加しても解析結果は残ります。サムネイルは取得できたものから表示されます。解析に失敗したときやプレイリストに取得できる項目がないときは、その行の **再試行** を押すか、入力欄を空にして **⌘R** で失敗した分だけまとめて再解析できます。不要な行は右端の **×** で外し、入力欄を空にして Enter を押すとチェックした分をダウンロードします。タイトルをクリックすると保存名を変更できます。**トリミング…** では、残す区間を最大8か所まで指定できます。元動画を一時的にダウンロードし、選んだ区間を字幕なしのMP4にまとめます。動画・オーディオ・画像は初回に「元の形式」が選ばれます。動画とオーディオは、それぞれ最後に選んだ形式を記憶します。
- **保存した動画やオーディオに連番を付ける**　**保存したファイルを連番リネーム…** をクリックすると、**リスト順** に **1, 2, 3** と番号を付けたプレビューが開きます。一緒に名前を変更する字幕ファイルの件数も確認できます。変更や取り消しは一覧と **Finderで表示** にも反映されます。
- **問題を調べる**　メニューバーから **診断とログ…** を開きます。**問題を報告…** で選んだ項目と任意の環境情報を確認できます。MacEase は報告のために通信しません。ブラウザで GitHub の報告ページを開いたときだけ、表示された項目が渡されます。ログやファイル名、パスは含まれません。

取り消し後に履歴を保存できなかった場合は、復元できた件数と履歴の保存エラーをお知らせします。[ユーザーガイド（英語）](docs/guide.md)に、対応形式、設定、操作を取り消せる条件をまとめています。

<details>
<summary>フォルダの操作、変換の進捗、設定画面を見る</summary>

<p>
<img src="docs/images/folder-ja.png" width="205" alt="フォルダを右クリックしたときの MacEase メニュー">
<img src="docs/images/activity-run-ja.png" width="420" alt="48 枚中 31 枚の変換が完了したアクティビティ">
</p>

<img src="docs/images/settings-finder-ja.png" width="640" alt="画像の右クリックメニューに表示する操作を選択">

</details>

## インストール

**Apple Silicon 搭載の Mac**（**macOS 26 以降**）で動作します。

1. [公式ダウンロードページ](https://macease-site.pages.dev/ja/#download)から `MacEase-<version>.dmg` をダウンロードします。必要に応じて SHA-256 チェックサムを確認し、DMG を開いて **MacEase** を **アプリケーション** にドラッグします。DMG を開くときに macOS が確認を求める場合があります。
2. **MacEase** を開きます。リリース版は自己署名で、Apple の公証を受けていません。初回起動を macOS がブロックした場合は、**システム設定 > プライバシーとセキュリティ** の **このまま開く** をクリックしてください。
3. ウェルカムウインドウで Finder 拡張機能の **オンにする** をクリックします。Finder でファイルやフォルダを右クリックし、**MacEase** から操作を選べます。

<details>
<summary>ターミナルからインストールする（リリース証明書を自動検証）</summary>

MacEase が起動している場合は終了してから、次を実行します。

```sh
(
  set -eu
  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT
  cd "$work"
  base=https://github.com/TKY-27/MacEase/releases/latest/download
  /usr/bin/curl -qfsSL --proto '=https' --proto-redir '=https' "$base/install.sh" -o install.sh
  /usr/bin/curl -qfsSL --proto '=https' --proto-redir '=https' "$base/install.sh.sig" -o install.sh.sig
  /usr/bin/codesign --verify --strict --detached install.sh.sig \
    -R='identifier "io.github.tky27.MacEase.install" and certificate leaf = H"9082dc4834d061b107dee9605c0c7fbabb5ca3c7"' install.sh
  /bin/bash install.sh
)
```

スクリプト実行前に `codesign` がリリース証明書との一致を検証し、DMG とアプリの署名を確認したうえで `/Applications` に配置します（この手順では **このまま開く** は不要です）。

</details>

## ソースからビルドする

同梱ツールの小型化とインストール時の可逆圧縮で、ディスク使用量を抑えています。連番のプレビューでは並べ替え結果を、ダウンロードでは検証済みのメディア情報を再利用します。Matroska のヘッダを読む際のメモリ確保も減らしました。

Xcode 26 以降（macOS 27 向けの機能は Xcode 27）と [Homebrew](https://brew.sh) が必要です。不足しているビルドツール（XcodeGen、CMake、Meson、Ninja、pkg-config、Rust 1.93+、Go、Python 3.11）や固定バージョンの依存関係は `make bootstrap` でまとめて準備できます。

```sh
git clone https://github.com/TKY-27/MacEase.git
cd MacEase
make bootstrap     # ビルドツールの導入・依存関係のビルド・Xcode プロジェクト生成
make install-dev   # MacEase Dev をローカル署名付きで /Applications に配置して起動
make test-quick    # 普段の確認用。実時間で待つダウンロードテスト 2 件を除く
```

パッケージの全件確認には `make test`、実機でビルドからアプリのテストまでまとめて行うには `make test-device` を使います。

## ドキュメント

詳細ドキュメントは英語で管理しています。

- **[User Guide & Supported Formats](docs/guide.md)** — 機能一覧、Finderプレビュー、写真・動画エディタ、対応フォーマット表、設定、FAQ
- **[Documentation Index](docs/README.md)** — 設計・同梱ランタイム・検証記録など `docs/` 内の文書一覧
- **[Product Specification](docs/SPEC.md)** — 各機能の動作と受け入れ条件
- **[Architecture Decision Records](docs/adr/README.md)** — 技術・UX 上の意思決定の記録
- **[Contributing](CONTRIBUTING.md)** — コマンド一覧、コードスタイル、テスト方針、リリース手順
- **[Security Policy](SECURITY.md)** — 脆弱性の報告窓口、署名方式、実行時の境界設計
- **[Changelog](CHANGELOG.md)** / **[Code of Conduct](CODE_OF_CONDUCT.md)**

## ライセンス

MacEase 本体は [MIT ライセンス](LICENSE)です。同梱ライブラリ・モデル・独立実行ヘルパーにはそれぞれのライセンスが適用されます（アプリの **設定 > 情報 > サードパーティ製ソフトウェアのライセンス表記** および [docs/media-tools.md](docs/media-tools.md) を参照）。メニュー操作の設計は [Flect](https://github.com/Konayukiw/Flect) から着想を得て、macOS 向けに独自実装しています。
