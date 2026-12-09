<div align="center">

<img src="docs/images/app-icon.png" width="112" alt="MacEase のアプリアイコン">

# MacEase

**[English](README.md) | 日本語**

Finder の右クリックメニューから、ファイルやフォルダの変換・圧縮・編集・プレビュー・整理をすべて Mac 上で完結できるツールキットです。

</div>

---

**Apple Sillicon搭載の Mac**（**macOS 26 以降**）で動作します。

## インストール

1. [公式ダウンロードページ](https://macease-site.pages.dev/ja/#download)から `MacEase-<version>.dmg` をダウンロードして開き（必要に応じて SHA-256 チェックサムを確認）、**MacEase** を **アプリケーション** にドラッグします。（dmgファイルのマウント時に確認が求められる場合があります。）
2. **MacEase** を開きます。リリース版は自己署名（Apple の公証なし）のため初回起動時に確認が求められます。**システム設定 > プライバシーとセキュリティ** の **このまま開く** をクリックしてください。
3. ウェルカムスクリーンで Finder 拡張機能の **オンにする** をクリックすれば準備完了です。Finder でファイルやフォルダを右クリックし、**MacEase** から操作を選べます。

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
