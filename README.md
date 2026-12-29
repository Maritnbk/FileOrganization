# 文件整理（File Organizer）

<p align="center"><img src="Assets/icon-glass.svg" alt="文件整理 App 图标" width="160"></p>

## 简介

**文件整理**是一款原生 macOS 文件整理小工具，把日常整理下载目录最常用的三个操作整合成一步到位的流程：**① 移动文件 → ② 重命名文件名 → ③ 删除空文件夹**，支持先预览、再执行，全程实时日志。

- 原生 SwiftUI 编写，无第三方依赖，无需 Xcode 工程即可用脚本一键构建
- 通用二进制（Apple Silicon + Intel），支持 macOS 14.0+
- 玻璃质感图标，贴合 macOS 26（Tahoe）设计语言
- **Furrow · 工作底稿**界面：暖纸色桌面、左设置右计划的双栏工作底稿，橙色只做信号，保留原有三步整理流程

<p align="center"><img src="docs/ui/07-furrow-native.png" alt="文件整理 · Furrow 工作底稿界面" width="720"></p>

> 当前界面采用 **Furrow · 工作底稿** 主题，取代此前的 Coral · 纸面与墨色。数据模型、文件操作引擎与安全约束保持不变；旧版界面截图仍保留在 `docs/ui/` 中。


## 界面设计：Furrow · 工作底稿

这一版把文件整理做成一张摊开的排版工作底稿，参考同名网页概念的字体、配色与节奏：

- **暖纸色桌面**托住两张纸：左侧是带 `form / 01` 标记的「整理设置」，右侧是带 8px 橙色顶边的「执行计划」
- **左栏是一张排版表单**：步骤用橙色圆形编号 `01 / 02 / 03`、虚线分隔、原生开关与复选框；规则行是查找 → 替换的紧凑输入
- **右栏是工作底稿**：大号「待整理 / 整理完成」标题、橙色计数徽章、四格统计（移动 / 重命名 / 清理 / 跳过）、编号清单、主操作与进度条
- **橙色只做信号**：主操作、计数徽章、步骤编号和计划顶边使用 `#FC6B33`；其余是纸色、墨色与细规则线
- **Red Hat 字体随应用打包**：标题与数字用 Red Hat Display，正文用 Red Hat Text，路径、编号与日志用 Red Hat Mono（SIL OFL）
- **原生控件与行为优先**：保留确认框、停止、实时日志与安全约束；开关、输入框、按钮仍是 macOS 原生控件，只重做了尺寸、层级与焦点样式
- 默认窗口 `1280×900`，最小 `1040×720`；左栏设置可滚动，右栏计划清单可滚动，分割条可拖拽调整左右比例
- **执行记录高度可调**：右栏「执行记录」上方的分隔把手可上下拖动（悬停变为上下箭头光标），拖动时实时调整计划清单与日志区高度，松手后自动记住

## 功能特性

- **源/目标文件夹自由选择**：可设置目标文件夹不与源文件夹相同
- **移动文件**：把子文件夹里的文件全部移动到源文件夹，或移动到自定义目标文件夹；同名文件跳过、绝不覆盖；可选「同时移动文件夹」
- **清理文件名**：删除替换文件名中的指定文本；重命名规则可自由增删改，支持忽略大小写、是否连同扩展名；另有「字母改为大写」开关
- **删除空文件夹**：递归删除空文件夹（不删源文件夹本身）；默认移到**废纸篓**，删错了能拖回来
- **预览+实时日志**：先查看将执行的操作列表，确认无误后再运行；每一步的统计与跳过原因实时显示
- **执行前确认**：点「开始整理」会先告诉你「将移动 N 项、重命名 N 项、删除 N 个空文件夹、跳过 N 项」，确认后才动手
- **随时可停**：运行中出现「停止」按钮，点了在下一个文件操作之前停下，已完成的部分保留、没做的原样不动


## 安装使用

1. 从 [Releases](https://github.com/Maritnbk/FileOrganization/releases) 下载并解压
2. 将 `文件整理.app` 拖入「应用程序」文件夹

> 要求 macOS 14.0 及以上版本。

**首次打开被拦截怎么办？**

Release 里的 app 是 ad-hoc 签名（没有 Apple 开发者证书、没有公证），macOS 会提示
「无法验证开发者」。两种办法任选：

- 在 Finder 里**右键**（或按住 Control 点击）→「打开」→ 再点一次「打开」；
- 或在终端执行：`xattr -dr com.apple.quarantine /Applications/文件整理.app`

## 源码构建

前置条件：**完整 Xcode**（不只是 Command Line Tools）。

> 为什么命令行工具不够：这个 app 用了 SwiftUI 的宏（`@State` 等），宏插件
> `libSwiftUIMacros.dylib` 只随 Xcode 分发，且在 `Platforms/` 下而不在 toolchain 里。
> 只装 CommandLineTools 时 `./build.sh` 会明确提示并退出，而不是抛一堆宏错误。

```bash
./build.sh        # 构建 build/文件整理.app（通用二进制 + 玻璃图标 + ad-hoc 签名）
./build.sh test   # 先跑 headless 自测（172 条断言），再构建
```

- 版本号自动从 git tag 推导（`v1.0.0` 之后 1 个提交 → `1.0.0.1`，构建号 = 提交数），也可覆盖：
  `VERSION=1.2.3 BUILD_NUMBER=42 ./build.sh`
- 字体：`Resources/Fonts/` 内已包含 Furrow 主题使用的 Red Hat Display / Text / Mono 字体与 OFL 许可，构建时复制到 app 的 `Contents/Resources/Fonts`，无需联网
- 图标说明：首次构建会优先用系统 QuickLook 将 `Assets/icon-glass.svg` 渲染为 1024px PNG；QuickLook 不可用时自动回退到 `sips`。产物缓存于 `build/icon.png` 与 `build/icon-cache/`，源文件不变时后续构建直接复用
- **图标生成失败不影响构建**：在 SSH / CI 等没有图形会话的环境里 QuickLook 起不来，脚本会打印警告并继续，产出无自定义图标的 app（功能完全一致）

## 测试

```bash
./build.sh test
```

172 条断言，覆盖三个步骤的边界情况：重命名作用域（不误改目标文件夹里的旧文件）、
目标文件夹保护、移动/改名冲突、非法文件名、符号链接、大小写改名回滚、停止信号、
废纸篓、以及「预览说的 == 执行做的」。测试是 headless 的（不依赖 GUI），
全部跑在临时目录里。

## 项目结构

```
Sources/
  Models.swift    数据模型：OrganizeOptions / FileOp / OrganizePlan / OrganizeResult
  Steps.swift     三个步骤的纯逻辑：FileTreeScanner / MoveStep / RenameStep / CleanupStep
  Engine.swift    编排器：makePlan（算）/ run（做）/ stream（UI 事件流）
  AppMain.swift   应用模型、窗口入口与运行状态
  FurrowUI.swift  Furrow · 工作底稿界面（双栏布局、设置表单、计划清单、按钮与日志台）
  DesignTokens.swift Furrow 配色、字体、圆角与间距常量
Resources/Fonts/  Red Hat 字体与 OFL 许可
Tests/            自测（main.swift 过程式断言 + Support.swift 夹具）
Tools/            图标后处理小工具
build.sh          一键构建脚本
```

## 已知限制

- **移动与改名不可撤销**。删空文件夹默认走废纸篓（可恢复），但移动和重命名没有撤销。执行前请先点「预览（干跑）」看一遍，确认框也会告诉你一共要动多少项。
- **符号链接按链接本身处理，不跟随**。指向目录的链接会被当成文件搬走，链接目标的内容不受影响。
- **首次访问某些目录会弹授权框**。macOS 14 起，访问「下载」「桌面」「文稿」需要用户确认；如果点过「不允许」，要去「系统设置 → 隐私与安全性 → 文件与文件夹」里重新勾选。
- **没有公证（notarization）**。Release 里的 app 是 ad-hoc 签名，首次打开会被 Gatekeeper 拦一次，解法见上面的安装说明。
- **不做 App Sandbox**。这是有意的：沙箱下无法在任意用户选择的目录之间移动文件，除非逐个目录授权，体验会差很多。
- **iCloud 未下载的文件不会被处理**。它们显示为隐藏的 `.文件名.icloud` 占位文件，移动与重命名都会跳过（隐藏文件一律不动）；含这类文件的文件夹也不会被当成空文件夹删掉。想让它们参与整理，先下载完再跑。
- **只处理本地磁盘**。网络卷、外置卷、Time Machine 快照目录都没测过，别拿重要数据试。
- **不支持正则表达式**。重命名规则是字面量替换（可忽略大小写），从上到下依次应用。

## 常见问题

**构建报 `external macro implementation type 'SwiftUIMacros.StateMacro' could not be found`**

编译器起不来宏插件，两种原因：

1. 只装了 CommandLineTools → 装完整 Xcode；
2. 当前 shell 已被外层沙箱限制（部分 CI、容器、受限终端）→ 脚本会自动改用
   `-disable-sandbox` 重试。仍失败时可手动加参数：

   ```bash
   swiftc -disable-sandbox \
     -plugin-path /Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins \
     ...
   ```

**为什么「同时移动文件夹」在源=目标时没反应？**

此时文件本来就在目标文件夹里，文件夹不需要移动。界面会显示提示，日志也会说明，
不会静默跳过。

## 更多

- [更新日志](CHANGELOG.md)——每一版改了什么
- [参与贡献](CONTRIBUTING.md)——构建方式、测试写法、提交前检查清单

## 开源协议

 [MIT License](LICENSE)
