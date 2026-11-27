# My Relaunch

My Relaunch 是一个面向 macOS 26+ 的全屏应用启动器。产品采用真实桌面壁纸、系统玻璃材质和 Mac 中各应用自己的图标，提供搜索、分页、文件夹、拖拽整理和真实应用启动。

工程基于 [STACK-42/relaunch](https://github.com/STACK-42/relaunch) 的 MIT 许可代码改造。视觉与架构目标见工作区根目录的 `DESIGN.md`。

## 当前阶段

当前处于 **M0：工程隔离与基线搭建**。本阶段完成以下基础：

- 独立可执行文件 `MyRelaunch` 与 Bundle ID `com.myrelaunch.launchpad`。
- 独立布局目录 `~/Library/Application Support/MyRelaunch`。
- 最低系统版本 macOS 26。
- 未配置 My Relaunch 签名与发布源之前，自动更新保持关闭。
- 构建时保留旧 App，安装和打包遇到已有目标时停止，不覆盖用户文件。
- 领域测试和可重复的 500 应用算法性能基线。

当前界面与交互主要来自上游 Relaunch。Aurora Glass 视觉、壁纸上下文重构、可见项渲染和状态模型拆分将在后续里程碑完成。

## 环境

- macOS 26 或更高版本
- Xcode 或 Xcode Command Line Tools
- Apple Silicon 与 Intel 源码构建

## 测试

```sh
swift test
swift test --filter PerformanceBaselineTests
```

性能报告需要同时记录硬件、macOS 小版本、样本量、冷/暖缓存和 XCTest 测量值。当前基线覆盖搜索、布局规范化与网格命中测试；窗口首帧、动画、空闲能耗和常驻内存在对应里程碑测量。

## 构建

```sh
scripts/build.sh
open build/MyRelaunch.app
```

构建产物为 `build/MyRelaunch.app`。再次构建会把已有 App 移到带时间戳的 `.previous.app`，不会直接删除。

安装到 `/Applications`：

```sh
scripts/install.sh
```

安装脚本只安装当前源码构建，目标 App 已存在时会停止。不会下载 Relaunch 的发布包。

## 使用基础

| 操作 | 方式 |
| --- | --- |
| 打开或关闭 | Dock 图标、可选快捷键、触控板捏合或热角 |
| 翻页 | 双指滑动、鼠标滚轮、Command + 左右方向键或页点 |
| 搜索 | 直接输入，方向键选择，Return 启动 |
| 整理 | 拖拽应用，屏幕边缘停留跨页 |
| 新建文件夹 | 将一个应用放到另一个应用上并短暂停留 |
| 重命名文件夹 | 打开文件夹后点击标题 |
| 关闭 | Esc、点击空白或 Command-W |

触控板捏合依赖上游私有接口，默认关闭，并需要在目标 macOS 26 小版本上单独验收；核心操作可使用 Dock 和快捷键。

## 设置

```sh
defaults write com.myrelaunch.launchpad hotkey "ctrl+opt+l"
defaults write com.myrelaunch.launchpad hotCorner bottomLeft
defaults write com.myrelaunch.launchpad columns -int 6
defaults write com.myrelaunch.launchpad rows -int 3
defaults write com.myrelaunch.launchpad pinch -bool true
```

修改后重启应用。默认快捷键保持关闭，避免与其他应用冲突。

## 更新与卸载

自动更新在独立发布源和签名配置完成前保持关闭。卸载流程保留布局与设置，数据默认位于 `~/Library/Application Support/MyRelaunch`。

## 许可

本项目保留 Relaunch 的 MIT 许可与版权声明：`Copyright (c) 2026 Ahmed Alghali`，详见 `LICENSE`。Sparkle 等依赖遵循各自许可。My Relaunch 与 Apple、Relaunch 原作者均无隶属或背书关系。
