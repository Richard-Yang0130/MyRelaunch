# My Relaunch

<img src="Resources/MyRelaunchIcon.png" width="112" alt="My Relaunch 图标">

My Relaunch 是一个面向 macOS 26+ 的原生全屏应用启动器。它使用 AppKit/SwiftUI、当前桌面的真实壁纸、系统玻璃材质和应用自身图标，提供搜索、分页、文件夹、拖拽整理与真实应用启动。

工程基于 [STACK-42/relaunch](https://github.com/STACK-42/relaunch) 的 MIT 许可代码改造，具有独立的 Bundle ID、布局目录和更新配置。视觉、架构与验收目标见[设计文档](docs/DESIGN.md)。

## 当前阶段与实现状态

当前 **M1–M5 核心实现与本地发行流程已完成**。动态壁纸、私有捏合、Developer ID 签名、公证和公开更新源属于独立配置或增强项，状态如下表；这些配置不被冒充为已完成。

### 核心原生路径

- **界面与窗口**：全屏非激活面板、macOS 26 Liquid Glass、壁纸亮度遮罩，以及减少透明度时的实体背景回退。
- **真实内容**：扫描 `/Applications`、`~/Applications`、系统应用和 Utilities，读取本地化名称与 Bundle 元数据，使用真实图标；同 Bundle ID 多副本按布局和位置规则稳定选择。
- **后台工作**：应用扫描、图标渲染、壁纸解码与处理均在后台执行；扫描和壁纸使用代际提交，图标与壁纸缓存有容量上限，可见项目优先加载。
- **壁纸**：通过 `NSWorkspace` 公开接口读取当前显示器的静态壁纸和显示选项；Space 切换立即使旧显示上下文失效。动态/Aerial 适配器默认没有注入，见下文增强项状态。
- **完整交互**：搜索与中文 IME 输入路径、分页、文件夹打开/重命名/解散、拖拽重排与跨页、真实启动、启动失败反馈，以及在访达中显示。
- **状态与持久化**：显示/隐藏、搜索、文件夹和拖拽由独立状态模型协调；布局采用版本化 JSON、revision 顺序、后台单写入者、原子保存、已知良好备份、损坏文件保留和退出前 flush。
- **键盘与辅助功能**：方向键、Tab/Shift-Tab、Return、Space、Esc、Command-W/Command-Q 路径，以及应用、文件夹、搜索和分页的无障碍标签；已接入减少动态效果、减少透明度和增强对比度。
- **旧数据**：首次没有 My Relaunch 布局时尝试只读导入旧 Launchpad 数据库，也可从右键菜单再次恢复；旧版 My Relaunch JSON 有显式迁移和原文件保留路径。SQLite 使用 `immutable=1`，不写 Apple 的数据库。

VoiceOver、大文本、多显示器、Stage Manager、全屏应用、睡眠唤醒及连续交互仍需按 `DESIGN.md` 第 15/17 节做实机验收，不能仅由代码存在推断通过。

### 增强项与发行状态

| 项目 | 当前状态 |
| --- | --- |
| 动态/Aerial 壁纸 | **默认关闭**。组合根没有提供动态适配器；私有 Store/Aerial 解析未启用，无法取得已验证显示器/Space 映射时使用公开静态壁纸路径。 |
| 私有触控板捏合 | **默认关闭**。右键点击菜单栏图标可开启或关闭“四指捏合打开”。依赖私有 `MultitouchSupport`，实际触发和与 macOS 系统手势的共存仍需用触控板验证。 |
| 快捷键与热角 | 均已实现，默认不配置；Dock 始终可用。F4/Launchpad 专用键拦截未实现。 |
| 登录项 | 已接入 `SMAppService` 和右键开关；仍需在目标系统验证安装、更新和卸载的端到端行为。 |
| Sparkle 更新 | 已集成 Sparkle 2.10.1 和手动检查入口；源 `Info.plist` 没有 feed 或公钥，因此默认不启动更新器。自动检查和自动更新默认关闭。尚未配置或验证 My Relaunch 更新发布。 |
| 卸载 | 应用内卸载经确认后将 App 移到废纸篓，保留布局与设置。脚本不提供数据删除；没有静默清理或数据删除流程。 |
| 签名与公证 | 构建/打包脚本保留 `SIGN_IDENTITY`、`NOTARY_PROFILE` 入口，但仓库不包含证书、公证凭据或已公证产物，未宣称已配置或通过公证。 |
| 性能 | 支持 XCTest 算法基线、真实窗口首帧/动画事务探针、100 次开合和外部内存/空闲 CPU 采样；最近一次实测结果见下文。 |

## 环境

- macOS 26 或更高版本
- Xcode 或 Xcode Command Line Tools，支持 Swift 6.2 工具链
- Apple Silicon 或 Intel 源码构建环境

依赖由 Swift Package Manager 解析；Sparkle 版本记录在 `Package.resolved`。

## 测试

在项目根目录运行：

```sh
swift test
swift test --filter PerformanceBaselineTests
```

普通测试覆盖搜索、布局、指标、目录扫描、图标版本/缓存、壁纸处理、窗口状态、模型集成和布局持久化。性能过滤器仅覆盖 500 应用搜索、布局规范化与网格命中测试等算法样本。

构建 App 后，可运行真实窗口的开关循环。程序在标准输出打印 P95、有效样本数和完成次数，默认循环 100 次，结束后停在隐藏状态。

```sh
MYRELAUNCH_BENCHMARK=1 build/MyRelaunch.app/Contents/MacOS/MyRelaunch
```

`warmOpen.p95_ms` 使用窗口 `displayIfNeeded()` 所在 Core Animation 事务的提交回调，不等同于屏幕光子出现时间。显示器真实光子延迟、翻页和拖拽帧率需结合 Instruments 或高速摄影继续分析。记录结果时附硬件、macOS 小版本、样本量和缓存状态。

2026-11-27 在当前 Apple Silicon 开发机、macOS 26.6.2 上完成 100 次真实开合：窗口提交回调 P95 为 **15.767 ms**，打开动画完成 P95 为 **278.691 ms**。外部 `footprint` 从 **54 MiB 到 61 MiB**，净增长 **7 MiB**。随后隐藏空闲 10 分钟，`top` 每 10 秒采样一次，共 60 次，记录的平均和最高 CPU 均为 **0.0%**（受工具显示精度限制）。

实机截图验收覆盖真实壁纸主网格、真实应用图标和搜索结果。搜索滚动由 `scrollPosition` 驱动；分页使用单一连续 `position`，左右 25% 偏移对照帧确认所有可见图标同步移动。104 项自动测试覆盖上述状态与边界。

2026-11-28，内建屏幕上对改动前后各跑 32 次开关，均在同一进程内完成。热开窗口提交 P95 为 24.3 → 24.6 ms，打开动画完成 P95 为 283.7 → 283.0 ms。该样本未显示热开提速。后台首屏图标预热有独立回归测试。

修改 `Sources/Relaunch/Resources/Localizable.xcstrings` 后，运行以下命令同步提交给 SwiftPM 的中英文资源。

```sh
xcrun xcstringstool compile Sources/Relaunch/Resources/Localizable.xcstrings --output-directory Sources/Relaunch/Resources --serialization-format text
```

## 构建 App

```sh
scripts/build.sh
open build/MyRelaunch.app
```

产物为 `build/MyRelaunch.app`。脚本会编译 release、复制 Sparkle.framework、生成图标并校验 plist；未设置 `SIGN_IDENTITY` 时进行 ad-hoc 签名，这不代表 Developer ID 签名或公证。

再次构建会把已有 App 移到带时间戳的 `.previous.app`，不会直接删除旧 App。构建还会把以下文件复制到 `Contents/Resources`：

- `MyRelaunch-LICENSE.txt`：项目根目录的 `LICENSE`；
- `Acknowledgements.txt`：Relaunch 来源、原版权声明 `Copyright (c) 2026 Ahmed Alghali` 与 MIT 全文；
- `Sparkle-LICENSE.txt`：已下载 Sparkle 的完整许可及其外部许可声明。

### 可选：注入自己的 Sparkle feed 和公钥

`Resources/Info.plist` 不包含上游或默认的 `SUFeedURL`/`SUPublicEDKey`。只有同时显式提供两个独立值时，构建脚本才把它们写入**新构建的 App 副本**，源 plist 不会被改动：

```sh
MYRELAUNCH_FEED_URL="https://releases.example.com/my-relaunch/appcast.xml" \
MYRELAUNCH_PUBLIC_ED_KEY="替换成自己的-base64-Ed25519-公钥" \
scripts/build.sh
```

feed 必须使用 HTTPS。不要把 Sparkle 私钥写入 plist、仓库或上述公钥变量。仅注入配置不等于更新链路已验收；自动检查和自动更新仍由源 plist 默认关闭，配置后可从右键菜单手动检查。

### 打包与安装

```sh
scripts/package.sh
scripts/install.sh
# 或安装到用户 Applications：
MYRELAUNCH_INSTALL_DIR="$HOME/Applications" scripts/install.sh
```

打包生成 ZIP、DMG 和 SHA-256 文件；任一目标已存在都会停止，不覆盖发行文件。安装只使用当前源码构建，目标 App 已存在时停止，不下载或替换 Relaunch。

`SIGN_IDENTITY` 和 `NOTARY_PROFILE` 是可选的本地发行配置入口，不是仓库已提供的配置。只有实际完成签名、公证、stapler 与 Gatekeeper 检查后，才能把对应产物称为已签名或已公证。

## 生成 appcast（仅独立发布配置）

`scripts/appcast.sh` 不发布或上传文件，也不使用 Relaunch 的仓库、feed 或签名身份。生成前必须显式准备：

1. `MYRELAUNCH_REPO=owner/repository`：My Relaunch 自己的仓库；
2. `MYRELAUNCH_GENERATE_APPCAST`：与当前 Sparkle 发行版匹配的 `generate_appcast` 可执行文件路径；
3. `MYRELAUNCH_SPARKLE_PRIVATE_KEY_FILE`：My Relaunch 独立 Ed25519 私钥文件路径。

```sh
MYRELAUNCH_REPO="owner/my-relaunch" \
MYRELAUNCH_GENERATE_APPCAST="/path/to/Sparkle/bin/generate_appcast" \
MYRELAUNCH_SPARKLE_PRIVATE_KEY_FILE="$HOME/.config/my-relaunch/ed25519-private-key" \
MYRELAUNCH_DOWNLOAD_URL_PREFIX="https://github.com/owner/my-relaunch/releases/latest/download/" \
scripts/appcast.sh dist/release-archives dist/appcast.xml
```

下载前缀可省略，此时仅由显式的 `MYRELAUNCH_REPO` 推导为对应 GitHub 仓库的 `releases/latest/download/`；需要版本化下载地址时应显式设置 `MYRELAUNCH_DOWNLOAD_URL_PREFIX`。还可用 `MYRELAUNCH_RELEASE_NOTES_URL_PREFIX` 设置独立的发行说明前缀。

输入目录存放要签名的 ZIP/DMG 等发行档案，输出 appcast 必须位于输入目录之外。Sparkle 在隔离副本中工作，不改写输入档案；输出已存在（包括符号链接）时脚本拒绝生成，发布到输出路径时也不会覆盖竞争创建的文件。

## 使用基础

| 操作 | 方式 |
| --- | --- |
| 打开或关闭 | 菜单栏图标单击，或使用 Dock 图标、可选快捷键及热角；右键菜单栏图标可切换四指捏合 |
| 翻页 | 双指滑动、鼠标滚轮、Command + 左右方向键或页点 |
| 搜索 | 直接输入，方向键选择，Return 启动 |
| 整理 | 拖拽应用，屏幕边缘停留跨页 |
| 新建文件夹 | 将一个应用放到另一个应用上并短暂停留 |
| 重命名文件夹 | 打开文件夹后点击标题 |
| 关闭 | Esc、点击空白或 Command-W |
| 设置、恢复布局、检查更新、卸载 | 右键点击启动器背景；只有完成更新配置后才显示检查更新 |

## 可选设置

```sh
defaults write com.myrelaunch.launchpad hotkey "ctrl+opt+l"
defaults write com.myrelaunch.launchpad hotCorner bottomLeft
defaults write com.myrelaunch.launchpad columns -int 6
defaults write com.myrelaunch.launchpad rows -int 3
```

修改后重启应用。快捷键和热角默认关闭。私有捏合默认也是关闭的；以下命令只用于专项测试，不是发布默认设置：

```sh
defaults write com.myrelaunch.launchpad pinch -bool true   # 专项验证时开启
defaults write com.myrelaunch.launchpad pinch -bool false  # 恢复默认关闭
```

私有捏合可能请求修改当前用户/主机的共享触控板设置，并影响“张开显示桌面”。在完成目标 macOS 26 小版本 ABI 与条件恢复验收前，应保持关闭。

## 卸载与数据

应用右键菜单的 **Uninstall My Relaunch…** 会在确认后把 App 移到废纸篓，并保留：

- `~/Library/Application Support/MyRelaunch` 中的布局、备份和恢复文件；
- My Relaunch 的用户设置。

`scripts/install.sh --uninstall` 只给出手动移除说明，不删除 App、布局或设置。脚本和应用的卸载路径均未提供删除用户数据的流程，因此不存在绕过二次确认的数据删除入口；如未来增加删除功能，必须与普通卸载分开并再次显式确认。

## 许可与致谢

本项目保留 Relaunch 的 MIT 许可与原版权声明：`Copyright (c) 2026 Ahmed Alghali`，详见 `LICENSE` 和 `Resources/Acknowledgements.txt`。Sparkle 及其外部组件遵循各自许可，构建时一并复制到 App Resources。

My Relaunch 与 Apple、Relaunch 原作者均无隶属或背书关系。
