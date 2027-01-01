# <img src="docs/images/app-icon.png" width="40" height="40" align="center" alt="应用图标"> MacEase

MacEase 是一款开源 Mac 应用，可直接在访达右键菜单中转换、压缩、编辑图片、视频、音频与文档，并整理文件夹。

[安装](#安装) · [使用示例](#使用示例) · [用户指南](docs/guide.md) · [从源码构建](#从源码构建) · [文档](#文档)

<img src="docs/images/finder-menu.png" width="460" alt="访达右键菜单中展开的日文界面 MacEase 子菜单">

在访达中右键点按 PNG 图片，选择 **MacEase → Convert → JPEG**，即可在同一文件夹中保存 JPEG。上方截图为日文界面，其中 **Convert** 显示为 **変換**；MacEase 界面支持英文和日文。

[English](README.md) · [日本語](README.ja.md) · 简体中文

## 安装

需要搭载 Apple 芯片并运行 macOS 26 或更高版本的 Mac。

1. 从[官方下载页面](https://macease-site.pages.dev/#download)下载 `MacEase-<version>.dmg`，如有需要可核对 SHA-256 校验和。打开 DMG，将 **MacEase** 拖到 **应用程序**。
2. 打开 **MacEase**。正式版使用自签名证书，未经 Apple 公证；如果 macOS 阻止首次启动，请在 **系统设置 → 隐私与安全性** 中点按 **仍要打开**。
3. 在欢迎窗口中点按 **Turn On** 启用访达扩展，随后即可在访达中右键点按任意文件或文件夹使用 **MacEase**。

<details>
<summary>从终端安装并自动验证发布证书</summary>

如果 MacEase 正在运行，请先退出，然后执行以下命令：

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

Bash 运行脚本前，`codesign` 会核对固定的发布证书；安装程序随后会验证 DMG 与应用签名并安装到 `/Applications`，无需点按 **仍要打开**。

</details>

## 使用示例

所有转换、压缩和编辑均在 Mac 本机完成，默认保留原文件并在同一文件夹保存新文件。

处理后的图片、视频和音频不会保留位置信息、标题、封面等嵌入式元数据；开启 **Replace original** 替换原文件时也是如此。如需保留这些元数据，请保留原文件。

| 目的 | 在 MacEase 中选择的操作 |
| --- | --- |
| 将图片或视频压缩到 5 MB 以内 | 在 **Compress → Custom Size…** 中输入 `5`，点按 **Preview…** 检查画质；也可选择 **Discord** 或 **X** 预设 |
| 批量转换多张图片 | **Convert → JPEG** 会为每张图片单独保存一个文件 |
| 将 Office 文档转换为 PDF | 同时选中 DOCX、PPTX 和 XLSX 文件，选择 **Convert → PDF** 在每份原文件旁保存 PDF |
| 导出文档和幻灯片 | 对 DOCX 和 PPTX 使用 **Convert**，可按页或按幻灯片导出 PNG、JPEG、SVG，或按整份文档导出 Markdown、HTML、TXT |
| 导出 Excel 表格 | **Convert → CSV** 或 **TSV** 会按工作表分别保存文件 |
| 遮挡照片中的地址 | 打开 **Edit Photo…**，按 `X` 切换到 **Redact**，选择 **Solid** 框选地址；遮挡后的 HDR 照片会另存为独立的 SDR 图片 |
| 剪掉视频多余片段 | 打开 **Edit Video…** 删除不需要的画面或静音片段 |
| 无损提取视频音轨 | **Extract Audio → Extract Original Audio** 直接复制原始音轨，不重新编码 |

<details>
<summary>文件夹整理、批量重命名、访达预览与音质设置</summary>

- 右键点按文件夹并选择 **Analyze…** 可查看空间占用明细。**Remove Duplicates…** 会逐字节比对文件，每组相同内容至少保留一份。**Remove Empty Folders…** 可在移入废纸篓前确认目标空文件夹，**Organize…** 则可在移动文件前预览 Apple 智能建议的分类目录。
- 右键点按文件夹并选择 **MacEase → Copy Path**，复制的路径会自动加上 Shell 引号，即使包含空格也可在终端输入 `cd ` 后直接粘贴。
- 在文件夹空白处右键点按并选择 **MacEase → Rename…**，可按类型或扩展名筛选并排序，带预览设置 **1, 2, 3**、**a, b, c** 或 **A, B, C** 连续编号。同时选中多个文件夹并点按右键，可批量修改文件夹本身的名称。连续编号仅支持 APFS 卷，不支持 exFAT 和 FAT32。
- 从右键菜单或菜单栏开启 **Show Finder Preview**，可在访达窗口旁停靠预览面板，直接按列排序 CSV 或免解压浏览 ZIP 压缩包。拖动面板外沿可调整宽度，两侧空间不足时可点按标签展开；关闭或切换应用后，可从菜单栏的 **Finder Preview** 重新打开。
- 转换音频时的比特率可在 **Settings → Audio** 中修改。初始默认值为 MP3 320 kbps、AAC 与 Vorbis 256 kbps、Opus 192 kbps，已修改的设置会予以保留。

<p>
<img src="docs/images/convert-en.png" width="250" alt="访达 MacEase 菜单中在 Convert 下选择 JPEG">
<img src="docs/images/compress-en.png" width="410" alt="将 13.4 MB 图片的目标大小设为 5 MB 的压缩窗口">
</p>

</details>

## 使用 yt-dlp 下载视频

1. 右键点按目标文件夹或其空白处，选择 **yt-dlp…**。
2. 粘贴公开链接并按 Return 开始解析。继续添加链接时已解析的项目会保留在列表中，也可用空格或换行分隔多条链接一次粘贴。
3. 点按右侧的 **×** 移除不需要的行，勾选要保存的项目并选择输出格式。
4. 点按 **Download**，或在清空输入框后按 Return，开始保存已勾选的项目。

<details>
<summary>重试、文件名与编号、格式记忆与片段裁剪</summary>

- 解析失败时，可点按该行的 **Retry**，或在输入框为空时按 ⌘R 批量重新解析所有失败链接。
- 点按标题可修改保存的文件名。下载完成后，在 APFS 卷上点按 **Rename Downloaded Files…** 可按 **Download Order** 预览连续编号及同步改名的字幕数量；重命名与撤销时，字幕文件和列表中的 **Show in Finder** 都会同步更新。
- 首次下载默认使用 **Original Format**，之后视频和音频会分别记住上次选择的格式。
- **Trim…** 会临时下载原视频，并将所选的最多 8 个区间合并为一个不含字幕的 MP4。

</details>

## 直接打开 MacEase

除了标准的访达右键菜单外，访达位于前台时还可使用以下两种右键手势，无需展开子菜单即可直接调用 MacEase。

| 连按两次右键 | 按住右键 |
| --- | --- |
| 直接打开 MacEase 操作菜单。 | 等待圆环填满后滑向目标项并松开即可执行；在圆心处松开可取消。 |
| <img src="docs/images/finder-double-click.png" width="300" alt="在访达中连按两次右键直接打开 MacEase 菜单"> | <img src="docs/images/finder-radial.gif" width="300" alt="在访达中按住右键打开环形菜单并选择转换"> |

两种手势默认开启，需要授予辅助功能以及控制访达的自动化权限。如果与其他应用的右键手势冲突，可在 **Settings → Finder Windows** 中单独关闭，或改为配合 Option 键触发。点按 **Customize and Try…** 可按文件类型分别设置环形菜单六个方向的操作。

在与 iCloud 云盘同步的“桌面”和“文稿”文件夹中，如果标准右键菜单未显示 MacEase，同样可以使用这两种手势。在图标或列表视图的空白处触发时目标为当前文件夹，在桌面空白处触发时目标为“桌面”文件夹。

## 访达与最近的操作

- 储存空间栏默认开启。在访达中选择 **显示 → 显示状态栏**，即可查看可用空间、总容量和所选文件的总大小；如果所选项包含文件夹或大小未知的项目，则仅显示项目数量。定位此栏需要辅助功能权限，读取所选项信息需要控制访达的自动化权限。
- 打开或切换到访达时，当前可见的 MacEase 窗口会移至当前空间。从 MacEase 切换到其他应用后再回到访达，焦点会回到上次使用的 MacEase 窗口以便继续输入；从 MacEase 直接点按访达或打开右键菜单时，访达会保持在前台。
- 在访达中选中文件后，从菜单栏的 MacEase 图标选择 **Quick Search…**，可按格式、目标大小或已保存的工作流程搜索并执行操作。正式版可在 **系统设置 → 键盘 → 键盘快捷键 → 服务** 中为 **MacEase…** 绑定快捷键。

<details>
<summary>进度、撤销、工作流程、设置迁移与问题报告</summary>

- 后台任务运行时可继续在访达中操作，随时通过菜单栏的 **Show Activity** 查看进度。活动窗口仅在出错或需要确认时自动打开，已完成的任务会从列表中清除。下载失败可在下载窗口或活动窗口重试，完成后可点按 **Show in Finder** 查看。如果编辑器保存失败，解决问题后在同一窗口重新保存即可清除错误提示。
- 要撤销某次操作，可在菜单栏的历史记录中找到该项并点按 **Undo**。如果文件已恢复但撤销历史记录未能保存更新，MacEase 会提示已恢复的项目数量。支持撤销的操作条件请参阅[用户指南](docs/guide.md)。
- 在访达中选中新文件后，从菜单栏最近操作中选择 **Repeat on Finder Selection…**，即可重复执行本次启动后已完成且支持复用的操作。
- 在 **Settings → Workflows** 中可保存图片或视频导出预设，以及按类型分类和编号的规则。通过 **Settings → Advanced → Transfer Settings** 可将菜单布局、预设和工作流程迁移到另一台 Mac；文件夹访问权限和历史记录会留在原设备。
- 从菜单栏打开 **Diagnostics & Logs… → Report Issue…** 可在本地预览报告草稿。MacEase 不会主动发送任何数据，仅在你通过浏览器打开 GitHub 表单时才会传递所选字段和可选的环境信息，不包含日志、文件名或路径。

</details>

<details>
<summary>查看文件夹菜单、转换进度与设置界面</summary>

<p>
<img src="docs/images/folder-en.png" width="205" alt="MacEase 的文件夹操作菜单">
<img src="docs/images/activity-run-en.png" width="420" alt="48 张图片中已转换 41 张的活动窗口">
</p>

<img src="docs/images/settings-finder-en.png" width="640" alt="访达菜单中的图片操作设置界面">

</details>

## 从源码构建

需要 Xcode 26 或更高版本以及 [Homebrew](https://brew.sh)；涉及 macOS 27 的功能需要 Xcode 27。运行 `make bootstrap` 会自动安装缺少的 XcodeGen、CMake、Meson、Ninja、pkg-config、Rust 1.93+、Go 和 Python 3.11，并编译固定版本的依赖项。

```sh
git clone https://github.com/TKY-27/MacEase.git
cd MacEase
make bootstrap     # 安装构建工具、编译依赖项并生成 Xcode 项目
make install-dev   # 构建、本地签名并启动 /Applications 中的 MacEase Dev
make test-quick    # 日常检查，跳过两项需按实际时长等待的下载测试
```

运行全部软件包测试请使用 `make test`；在 Mac 上一次完成构建、软件包和主应用验收测试请使用 `make test-device`。

## 文档

详细文档以英文编写。

- [用户指南与支持的格式](docs/guide.md) — 日常使用、访达预览、照片与视频编辑器、支持的格式、设置及常见问题
- [文档索引](docs/README.md) — 架构、随附运行环境、平台实测数据与发布检查等 `docs/` 目录文档汇总
- [产品规格](docs/SPEC.md) — 各功能的设计与验收标准
- [架构决策记录](docs/adr/README.md) — 关键技术与交互设计的选择依据
- [贡献指南](CONTRIBUTING.md) — 命令参考、代码风格、测试规则与发布步骤
- [安全策略](SECURITY.md) — 漏洞报告、代码签名与运行时隔离边界
- [更新日志](CHANGELOG.md) · [行为准则](CODE_OF_CONDUCT.md)

## 许可

MacEase 本体采用 [MIT 许可证](LICENSE)。随附的库、模型和独立运行的辅助程序保留各自的许可证，详见 **Settings → About → Third-Party Notices** 与[媒体工具文档](docs/media-tools.md)。

菜单交互设计受 [Flect](https://github.com/Konayukiw/Flect) 启发，针对 macOS 独立实现。
