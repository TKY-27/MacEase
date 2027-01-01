<div align="center">

<img src="docs/images/app-icon.png" width="112" alt="MacEase 应用图标">

# MacEase

**[English](README.md) | [日本語](README.ja.md) | 简体中文**

**右键即可转换、压缩和编辑文件。**

文件在本机处理。需要搭载 Apple 芯片并运行 macOS 26 或更高版本的 Mac。

</div>

---

在访达中选中文件或文件夹，点按鼠标右键，从 **MacEase** 菜单中选择操作。转换和压缩都在本机完成，无需将文件导入其他应用或上传到在线服务。默认情况下，MacEase 会保留原件，把处理结果存到同一文件夹。

转换、压缩或编辑图片、视频和音频时，MacEase 不会保留位置信息、标题、封面等嵌入式元数据。选择 **Replace original**（替换原件）时也一样。如果需要这些信息，请保留原件。

打开或切换到访达时，当前可见的 MacEase 窗口会移到当前空间。如果你从 MacEase 切换到其他应用，再回到访达，就能在上次使用的 MacEase 窗口里继续输入。从 MacEase 直接点按访达时，访达会保持在前台。右键点按时也是如此，直到你选择需要打开窗口的操作。

储存空间栏默认开启。在访达中选择“显示 > 显示状态栏”，即可查看可用空间、总容量和所选文件的总大小。MacEase 需要“辅助功能”权限来定位此栏，还需要控制访达的“自动化”权限来读取所选项的信息。如果选中了文件夹或大小未知的项目，所选项信息只显示数量。

在文件上连按两次鼠标右键，即可直接打开 MacEase 菜单。按住右键可打开环形菜单。两种手势默认开启，都需要“辅助功能”和控制访达的“自动化”权限。如果与其他应用冲突，可在 **Settings > Finder Windows** 中单独关闭某个手势，或改为按住 Option 键时才触发。点按 **Customize and Try…**，可以为不同文件类型分别设置六个方向的操作。

<div align="center">
<table>
<tr>
<td align="center" width="50%">
<strong>连按两次右键</strong><br>
<img src="docs/images/finder-double-click.png" width="330" alt="在访达中连按两次右键打开 MacEase 菜单">
</td>
<td align="center" width="50%">
<strong>按住右键</strong><br>
<img src="docs/images/finder-radial.gif" width="330" alt="在访达中按住右键打开环形菜单的过程">
</td>
</tr>
</table>
</div>

在 iCloud 云盘中，包括与 iCloud 同步的“桌面”和“文稿”文件夹，如果访达的右键菜单没有显示 MacEase，仍可在访达位于前台时使用这两种手势。在图标或列表视图的空白处操作，目标是当前文件夹。在桌面空白处操作，目标是“桌面”文件夹。

在访达中选中文件，点按菜单栏中的 MacEase 图标，选择 **Quick Search…**，按格式、大小或已保存的工作流程查找操作。使用正式版时，可在“系统设置 > 键盘 > 键盘快捷键 > 服务”中为 **MacEase…** 设置快捷键。在 **Settings > Workflows** 中可以保存导出、分类和编号规则。为图片或视频指定压缩后的目标大小时，点按 **Preview…** 可对比原件和试压缩结果。

要对另一组文件执行相同的操作，请在访达中选中它们，打开菜单栏中的最近操作记录，选择 **Repeat on Finder Selection…**。此功能适用于本次启动后执行过且支持重复的操作。通过 **Settings > Advanced > Transfer Settings**，可将菜单布局、预设和工作流程迁移到另一台 Mac。文件夹访问权限和历史记录会留在本机。

后台任务运行时，可以继续在访达中工作。要查看进度，请从 MacEase 的菜单栏图标中选择 **Show Activity**。只有发生问题或需要确认时，活动窗口才会自动打开。成功的任务会立即从窗口中消失。要撤销操作，请在菜单栏的历史记录中找到它，然后点按 **Undo**。

下载失败时，可以在下载窗口或活动窗口中重试。原来的下载行会显示新的进度，完成后可点按 **Show in Finder** 查看文件。如果在编辑器中保存失败，请解决问题后在同一窗口重新保存，活动窗口中的错误提示会随之清除。

<div align="center">
<table>
<tr>
<td align="center" width="40%">
<img src="docs/images/convert-en.png" width="270" alt="在访达的 MacEase 菜单中为 PNG 图片选择转换为 JPEG">
</td>
<td align="center" width="60%">
<img src="docs/images/compress-en.png" width="410" alt="将 13.4 MB 图片的目标大小设为 5 MB">
</td>
</tr>
</table>
</div>

## 使用示例

- **压缩照片或录屏。** 在 **Compress** 中选择 **Discord** 或 **X** 等预设。如果附件大小上限为 5 MB，选择 **Compress ▸ Custom Size…** 并输入 `5`。
- **将 PNG 转换为 JPEG。** 选中一张或多张 PNG 图片，选择 **Convert ▸ JPEG**。每张图片都会单独保存为 JPEG。
- **离线转换 Office 文档。** 可以同时选中 PPTX、DOCX 和 XLSX 文件，选择 **Convert ▸ PDF**，在每份原件旁分别保存一份 PDF。演示文稿和 Word 文档还可导出为 PNG、JPEG、SVG、Markdown、HTML 和 TXT，图片按页保存。Excel 工作簿可按工作表导出 CSV 或 TSV。
- **分享前编辑照片或视频。** 如果照片中有需要遮挡的地址，选择 **Edit Photo…**，按 `X`，选择 **Solid**，然后画一个矩形盖住地址。在 HDR 照片上添加遮挡后，保存的副本为 SDR。在 **Edit Video…** 中可剪掉多余的片段或移除静音停顿。
- **整理文件夹。** 选择 **Analyze…** 查看哪些项目占用了空间。**Remove Duplicates…** 会逐字节比较文件，每组至少保留一份。**Remove Empty Folders…** 允许你先检查空文件夹，再将它们移到废纸篓。使用 **Organize…** 时，可以先查看 Apple 智能建议的文件夹，再决定是否移动文件。
- **在终端中切换目录。** 右键点按文件夹，选择 **MacEase ▸ Copy Path**。在终端中输入 `cd` 和一个空格，粘贴路径后按 Return 键。MacEase 会在需要时为路径加上引号，包括含有空格的路径。
- **批量按顺序重命名。** 在访达的文件夹空白处点按右键，选择 **MacEase ▸ Rename…**。按类型或扩展名筛选，排好顺序，再选择 **1, 2, 3**、**a, b, c** 或 **A, B, C**。确认预览后点按 **Rename**。要重命名多个文件夹本身，可同时选中这些文件夹并点按右键。连续编号需要 APFS 卷，exFAT 和 FAT32 不支持此功能。
- **查看 CSV 或 ZIP 文件。** 开启 **Show Finder Preview**，即可按列排序 CSV 数据，或直接浏览 ZIP 压缩包，无需解压。拖动面板外沿即可调整大小。如果访达两侧都没有足够空间，请点按标签页展开面板。要重新显示面板，请从 MacEase 菜单栏图标中选择 **Finder Preview**。
- **保留原始音轨。** 选择 **Extract Audio > Extract Original Audio**，直接复制音轨，无需重新编码。需要转换音频时，可在 **Settings > Audio** 中选择比特率。首次使用时，MP3 默认为 320 kbps，AAC 和 Vorbis 为 256 kbps，Opus 为 192 kbps。已有的设置会保留。
- **下载多个视频。** 右键点按目标文件夹，选择 **yt-dlp…**，粘贴用空格或换行分隔的公开链接。也可以每输入一条链接就按 Return 键，继续添加。缩略图会在加载完成后逐一显示。如果解析失败或播放列表中没有可用项目，点按对应行的 **Retry**，或在输入框为空时按 **⌘R** 重试所有失败的链接。点按 **×** 可移除一行。清空输入框后按 Return 键，即可下载勾选的项目。点按标题可更改保存的文件名。选择 **Trim…** 最多可保留八个片段。MacEase 会临时下载完整视频，将所选片段合并为一个不带字幕的 MP4。三种模式首次使用时都默认保留原格式。视频和音频模式会分别记住上次选择的格式。
- **为下载的文件编号。** 点按 **Rename Downloaded Files…**，按 **Download Order** 预览从 1 开始的编号，同时查看有多少个字幕文件会一起改名。重命名和撤销时，字幕都会跟随对应视频。下载列表和 **Show in Finder** 的目标也会同步更新。
- **在本机排查问题。** 从菜单栏打开 **Diagnostics & Logs…**。点按 **Report Issue…** 可预览包含预设字段的草稿，还可以选择是否附上环境信息。MacEase 不会自动发送任何内容。只有在浏览器中打开 GitHub 表单时才会传递这些字段。日志和文件详情不会包含在内。

如果 MacEase 已恢复文件，但无法更新撤销历史记录，它会告知已恢复的项目数量。有关支持的格式、设置和可撤销的操作，请参阅[用户指南](docs/guide.md)。

<details>
<summary>查看文件夹操作、转换进度和设置</summary>

<p>
<img src="docs/images/folder-en.png" width="205" alt="MacEase 的文件夹操作菜单">
<img src="docs/images/activity-run-en.png" width="420" alt="活动窗口显示 48 张图片中已转换 41 张">
</p>

<img src="docs/images/settings-finder-en.png" width="640" alt="访达菜单中的图片操作设置">

</details>

## 安装

需要搭载 **Apple 芯片**并运行 **macOS 26 或更高版本**的 Mac。

1. 从[官方下载页面](https://macease-site.pages.dev/#download)下载 `MacEase-<version>.dmg`。如有需要，可核对 SHA-256 校验和。打开 DMG，将 **MacEase** 拖到“应用程序”文件夹。
2. 打开 **MacEase**。正式版使用自签名证书，尚未经过 Apple 公证。如果 macOS 阻止首次启动，请在“系统设置 > 隐私与安全性”中点按“仍要打开”。
3. 在欢迎窗口中点按 **Turn On**，启用访达扩展。然后在访达中右键点按任意文件或文件夹，选择 **MacEase**。

<details>
<summary>从终端安装（自动验证发布证书）</summary>

如果 MacEase 正在运行，请先退出，然后执行以下命令。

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

`codesign` 会在 Bash 运行脚本之前，使用指定的发布证书验证脚本。安装程序随后会验证 DMG 和应用的签名，并将应用安装到 `/Applications`，无需点按“仍要打开”。

</details>

## 从源码构建

MacEase 通过缩小随附工具的体积和在安装时使用无损压缩来节省磁盘空间。批量重命名时会复用排序结果，处理媒体时会复用已验证的信息，读取 Matroska 文件头时也减少了内存分配。

需要 Xcode 26 或更高版本（macOS 27 的功能需要 Xcode 27）和 [Homebrew](https://brew.sh)。`make bootstrap` 会安装缺少的构建工具（XcodeGen、CMake、Meson、Ninja、pkg-config、Rust 1.93+、Go、Python 3.11），并构建指定版本的依赖项。

```sh
git clone https://github.com/TKY-27/MacEase.git
cd MacEase
make bootstrap     # 安装构建工具，编译依赖项，生成项目
make install-dev   # 构建、本地签名并启动 /Applications 中的 MacEase Dev
make test-quick    # 日常检查，跳过两项需要按实际时长等待的下载测试
```

`make test` 会运行所有软件包测试。要在 Mac 上完成构建、软件包和主应用测试，请运行 `make test-device`。

## 文档

- **[用户指南与支持的格式](docs/guide.md)** — 日常使用、访达预览、照片和视频编辑器、转换格式、设置及常见问题
- **[文档索引](docs/README.md)** — 架构、随附的运行环境、平台实测结果和发布检查
- **[产品规格](docs/SPEC.md)** — 产品设计与行为规范
- **[架构决策记录](docs/adr/README.md)** — 关键技术与交互设计的选择依据
- **[贡献指南](CONTRIBUTING.md)** — 命令参考、代码风格、测试规则和发布清单
- **[安全策略](SECURITY.md)** — 问题报告、代码签名和运行环境的隔离范围
- **[更新日志](CHANGELOG.md)** 和 **[行为准则](CODE_OF_CONDUCT.md)**

## 许可

MacEase 采用 [MIT 许可证](LICENSE)。随附的库、模型和独立运行的辅助程序保留各自的许可证，详见 **Settings > About > Third-Party Notices** 和 [docs/media-tools.md](docs/media-tools.md)。菜单交互设计受 [Flect](https://github.com/Konayukiw/Flect) 启发，macOS 版本独立实现。
