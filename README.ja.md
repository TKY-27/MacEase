<div align="center">

<img src="docs/images/app-icon.png" width="112" alt="MacEase のアプリアイコン">

# MacEase

**[English](README.md) | 日本語**

**Finder の右クリックメニューから、変換・圧縮・プレビュー・編集・整理をいつもの場所でサッと完結。**

すべて Mac 上でローカル処理 · 元のファイルを自動で保護 · メニューバーからすぐ「取り消す」 · Apple Silicon ネイティブ設計（macOS 26 以降）

</div>

---

MacEase は、日々のファイル作業を Finder のコンテキストメニューに統合するツールキットです。専用ウインドウへの読み込みやクラウドへのアップロードは不要。右クリックから操作を選ぶだけで元のファイルの隣に検証済みの結果を保存し（ゴミ箱経由の置き換えにも対応）、いつでも取り消せます。

<div align="center">
<table>
<tr>
<td align="center" width="44%">
<img src="docs/images/folder-ja.png" width="360" alt="Finder の右クリックメニューに表示された MacEase"><br>
<sub><b>Finder から直感操作</b> — 選択した項目に合うメニューだけを表示</sub>
</td>
<td align="center" width="30%">
<img src="docs/images/compress-ja.png" width="250" alt="目標サイズ指定の圧縮パネル"><br><br>
<img src="docs/images/activity-done-ja.png" width="250" alt="処理完了時のアクティビティ表示"><br>
<sub><b>サイズぴったりの圧縮</b> — 作業を邪魔しない進行表示</sub>
</td>
<td align="center" width="26%">
<img src="docs/images/menubar-ja.png" width="210" alt="メニューバーからの取り消しと Finder で表示"><br>
<sub><b>ワンクリックで取り消す</b> — メニューバーからいつでも復元</sub>
</td>
</tr>
</table>
</div>

## 使用例

- **右クリックからターミナルへ即移動**: フォルダやファイルを選び **MacEase ▸ パスをコピー** をクリックして、ターミナルで `cd <ペースト>` や `open <ペースト>` を実行するだけ。空白・引用符・日本語を含むパスも必要に応じて自動でシェルクォートされます。
- **Discord や X の容量制限にワンクリック圧縮**: 大きすぎる画面収録や写真を右クリックして **圧縮 ▸ Discord** / **X** を選ぶか、**サイズを指定…** で目標 MB を入力すれば、元のファイルを残したまま上限内に収めます。
- **Finder の隣でそのまま中身を確認**: **Finderプレビューを表示** をオンにすると、Finder ウインドウのサイズを変えずに読み取り専用パネルが追従。47言語のコードハイライト、並べ替え可能な CSV/TSV 表、Markdown、PDF、フォント、ZIP/TAR の中身、MKV や FLAC などのメディアまでその場で確認できます。
- **共有前のトリミング・注釈・墨消し**: **写真を編集…** / **動画を編集…** でセグメントのカットや無音部分の除去、ペンでの書き込みが可能。墨消しは対象ピクセルを処理前に上書きし、撮影情報以外の自由記述メタデータやサムネイルも自動で除去します。
- **散らかったフォルダを安全に整理**: バイト単位で一致を確認する **重複ファイルを削除…**（最後の1つは必ず保持）、**空のフォルダを削除…**、容量レポートの **分析…**、Apple Intelligence によるローカル自動仕分け **整理…** まで、すべて一括の **取り消す** に対応しています。

画像・動画・オーディオ・PDF・書類・アーカイブ・暗号化・メディアダウンロードの全機能と対応形式は **[User Guide & Supported Formats](docs/guide.md)** をご覧ください。

## インストール

**Apple Silicon 搭載の Mac**（**macOS 26 以降**）で動作します。

1. [公式ダウンロードページ](https://macease-site.pages.dev/ja/#download)から `MacEase-<version>.dmg` をダウンロードして開き（必要に応じて SHA-256 チェックサムを確認）、**MacEase** を **アプリケーション** にドラッグします（DMG ファイルのマウント時に確認が求められる場合があります）。
2. **MacEase** を開きます。リリース版はアップデート時も macOS の権限設定を引き継げるよう自己署名（Apple の公証なし）で配布しているため、初回起動時に確認が求められます。**システム設定 > プライバシーとセキュリティ** の **このまま開く** をクリックしてください。
3. ウェルカムウインドウで Finder 拡張機能の **オンにする** をクリックすれば準備完了です。Finder でファイルやフォルダを右クリックし、**MacEase** から操作を選べます。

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

Xcode 26 以降（macOS 27 向けの機能は Xcode 27）と [Homebrew](https://brew.sh) が必要です。不足しているビルドツール（XcodeGen、CMake、Meson、Ninja、pkg-config、Rust 1.93+、Go、Python 3.11）や固定バージョンの依存関係は `make bootstrap` でまとめて準備できます。

```sh
git clone https://github.com/TKY-27/MacEase.git
cd MacEase
make bootstrap     # ビルドツールの導入・依存関係のビルド・Xcode プロジェクト生成
make install-dev   # MacEase Dev をローカル署名付きで /Applications に配置して起動
make test          # ビルドスクリプト・分離検証・Go ブリッジ・Swift パッケージのテスト
```

## ドキュメント

詳細ドキュメントは英語で管理しています。

- **[User Guide & Supported Formats](docs/guide.md)** — 機能一覧、Finderプレビュー、写真・動画エディタ、対応フォーマット表、設定、FAQ
- **[Documentation Index](docs/README.md)** — 設計・同梱ランタイム・検証記録など `docs/` 配下の案内図
- **[Product Specification](docs/SPEC.md)** — 製品仕様と動作定義のマスタードキュメント
- **[Architecture Decision Records](docs/adr/README.md)** — 技術・UX 上の意思決定の記録
- **[Contributing](CONTRIBUTING.md)** — コマンド一覧、コードスタイル、テスト方針、リリース手順
- **[Security Policy](SECURITY.md)** — 脆弱性の報告窓口、署名方式、実行時の境界設計
- **[Changelog](CHANGELOG.md)** / **[Code of Conduct](CODE_OF_CONDUCT.md)**

## ライセンス

MacEase 本体は [MIT ライセンス](LICENSE)です。同梱ライブラリ・モデル・独立実行ヘルパーにはそれぞれのライセンスが適用されます（アプリの **設定 > 情報 > サードパーティ製ソフトウェアのライセンス表記** および [docs/media-tools.md](docs/media-tools.md) を参照）。メニュー操作の設計は [Flect](https://github.com/Konayukiw/Flect) から着想を得て、macOS 向けに独自実装しています。
