# 参与贡献

感谢愿意花时间改进这个工具。它很小，所以流程也很轻：**先跑通测试，再动代码，改完补一条测试。**

## 环境要求

- macOS 14.0+
- **完整 Xcode**（不是只有 Command Line Tools）

> 为什么必须完整 Xcode：界面用了 SwiftUI 的宏（`@State` 等），宏插件 `libSwiftUIMacros.dylib`
> 只随 Xcode 分发，且在 `Xcode.app/Contents/Developer/Platforms/MacOSX.platform/.../host/plugins` 下，
> 不在 CommandLineTools 里。缺它时 `./build.sh` 会直接告诉你，而不是抛一堆看不懂的宏错误。

## 构建与测试

```bash
./build.sh test   # 先跑 172 条断言，再构建 build/文件整理.app
./build.sh        # 只构建
```

只跑引擎与测试（不编译界面，最快）：

```bash
swiftc -sdk "$(xcrun --sdk macosx --show-sdk-path)" \
  -module-cache-path ./build/.modcache \
  -target arm64-apple-macosx14.0 \
  Tests/main.swift Tests/Support.swift Sources/Models.swift Sources/Steps.swift Sources/Engine.swift \
  -o build/self-test && ./build/self-test
```

**提交前请确保 `./build.sh test` 全绿、零告警。**

## 代码结构

| 文件 | 放什么 | 不放什么 |
|---|---|---|
| `Sources/Models.swift` | 数据模型与纯值类型：`OrganizeOptions`、`FileOp`、`OrganizePlan`、`OrganizeResult`、`CancellationToken` | 任何文件系统操作、任何 UI |
| `Sources/Steps.swift` | 三个步骤的纯逻辑：`FileTreeScanner`（扫盘）、`MoveStep`、`RenameStep`、`CleanupStep`，以及 `VirtualFS`（把「已搬走/已到达」叠加到磁盘视图上） | 日志输出、`Task` |
| `Sources/Engine.swift` | 编排：`makePlan`（算）、`run`（做）、`stream`（给 UI 的事件流） | 具体的移动/改名细节（在 Steps 里） |
| `Sources/DesignTokens.swift` | 界面常量：`Metric`（尺寸）、`Typography`（字体）、`Palette`（页面/卡片两个结构色） | 任何视图、任何逻辑 |
| `Sources/AppMain.swift` | SwiftUI 界面与 `AppModel`（`@MainActor`） | 文件系统操作、写死的数字 |
| `Tests/` | 自测 | — |
| `build.sh` | 构建脚本 | — |

**核心不变量**：`plan()` 报出来的条目数必须等于 `run()` 的 `moved + renamed + deletedEmptyFolders + skipped.count`。
这条由 `test15_plan_invariant_across_scenarios` 守着，动这两条路径时务必让它保持绿。

**界面约定**：

- 尺寸、字号一律取 `Metric` / `Typography` 里的常量，不要在视图里写 `.padding(6)` 这类裸数字——改比例时才能一处改完。
- 颜色只走语义色（`.primary` / `.secondary` / `Color.accentColor` / `Color(nsColor: .separatorColor)`）或 `Palette.page` / `Palette.card`；**不要写十六进制**，否则深色模式要维护两套。
- 卡片外观统一用 `.cardSurface()`（`CardSurface` 修饰符），不要再引入 `Form(.grouped)`——它会统一改写内边距，让卡片内部排布失控。
- 改界面后请**用真实窗口截图确认**，别只看预览：`ImageRenderer` 画不出 `TextField` / `Toggle` / `Form`，会给你一张几乎空白的图（详见《界面美化方案.md》11.2）。
- 窗口是**左右分栏**（左＝步骤设置，右＝预览与日志），比例存在 `@AppStorage("settingsPaneSplitRatio")`。调左右宽度时走 `Metric`，左栏最小 380pt、右栏最小 280pt 是硬下界（再窄左栏的规则行会被挤压、右栏日志无法阅读），改动前先看 `界面布局改版方案-左右分栏.md`。

## 加一条测试

测试是**顶层过程式断言**（`check(条件, "说明")`），不是 XCTest：

1. 在 `Tests/main.swift` 里写 `func testNN_说明() throws { ... }`；
2. 在文件末尾的 `main()` 里按顺序调用它；
3. 夹具用 `Tests/Support.swift` 的 `Sandbox`（自动建临时目录、`defer` 清理）和 `quietEngine()`。

```swift
func test22_xxx() throws {
    let sb = Sandbox("p22")
    defer { sb.cleanup() }
    sb.write("src/a.mp4")
    let engine = quietEngine()
    let plan = try engine.makePlan(organizeOptions(source: sb.url("src")))
    check(plan.count == 1, "应计划 1 项，实际 \(plan.count)")
}
```

**三个坑，都踩过：**

- **顶层语句只能写在名为 `main.swift` 的文件里**。所以夹具放 `Support.swift`（纯声明），别在别的文件里写 `let x = ...`。
- **断言别写「总数相等」**。两侧同时漏报时总数恰好相等，测试会假绿。要断言具体的分类计数，并且先断言「夹具本身符合预期」。
- **涉及路径身份的测试要用不带末尾斜杠的 URL**（`URL(fileURLWithPath: path, isDirectory: false)`）。`FileManager.contentsOfDirectory` 返回的目录 URL 带斜杠，`URL ==` 会判成不相等——这正是 D11 的成因。

## 提交信息

沿用仓库现有风格，用 `类型: 说明` 前缀：

```
fix: 重命名不再波及目标文件夹里的原有文件
feat: 执行前确认框
docs: README 补充 Gatekeeper 说明
test: 补 test22 覆盖 xxx
build: 版本号改为从 git tag 推导
```

一次提交做一件事。修 bug 的提交请带上对应的测试。

## 提交前检查清单

- [ ] `./build.sh test` 全绿
- [ ] 新增/修改的行为有测试覆盖；修 bug 的测试在修复前是红的
- [ ] 用户可见的变化写进 `CHANGELOG.md` 的「未发布」
- [ ] 改了界面文案或行为，同步更新 `README.md`
- [ ] 没有引入第三方依赖（这个项目刻意保持零依赖）

## 两个容易踩的坑（写在这里省得你再查一遍）

1. **路径比较用 `.path`，不要用 `URL ==`**。`URL` 的相等包含「是否目录路径」这一层，取决于 URL 是怎么拼出来的，不是路径的真实含义。
2. **shell 脚本里变量后紧跟中文，一律写 `${VAR}`**。`echo "版本：$VERSION（build 1）"` 在 UTF-8 locale 下会把全角字符当成变量名的一部分，报 `VERSION�: unbound variable`。

## 报告问题

请用 [Issue 模板](.github/ISSUE_TEMPLATE) 提交，**附上版本号（界面上没有的话看 `文件整理.app/Contents/Info.plist` 的 `CFBundleShortVersionString` 与 `CFBundleVersion`）和日志区里出错那几行**。
能复现的文件名/目录结构最有帮助——这个工具的问题基本都和「路径长什么样」有关。
