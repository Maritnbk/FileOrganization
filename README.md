# 文件整理（File Organizer）

<p align="center"><img src="Assets/icon-glass.svg" alt="文件整理 App 图标" width="160"></p>

## 简介

**文件整理**是一款原生 macOS 文件整理小工具，把日常整理下载目录最常用的三个操作整合成一步到位的流程：**① 移动文件 → ② 重命名文件名 → ③ 删除空文件夹**，支持先预览、再执行，全程实时日志。

- 原生 SwiftUI 编写，无第三方依赖，无需 Xcode 工程即可用脚本一键构建
- 通用二进制（Apple Silicon + Intel），支持 macOS 14.0+
- 玻璃质感图标，贴合 macOS 26（Tahoe）设计语言

## 功能特性

- **源/目标文件夹自由选择**：可设置目标文件夹不与源文件夹相同
- **移动文件**：把子文件夹里的文件全部移动到源文件夹，或移动到自定义目标文件夹；同名文件跳过、绝不覆盖；可选「同时移动文件夹」
- **清理文件名**：删除替换文件名中的指定文本；重命名规则可自由增删改，支持忽略大小写、是否连同扩展名；另有「字母改为大写」开关
- **删除空文件夹**：递归删除空文件夹（不删源文件夹本身）
- **预览+实时日志**：先查看将执行的操作列表，确认无误后再运行；每一步的统计与跳过原因实时显示


## 安装使用

1. 从 [Releases](https://github.com/Maritnbk/FileOrganization/releases) 下载并解压
2. 将 `文件整理.app` 拖入「应用程序」文件夹

> 要求 macOS 14.0 及以上版本。

## 源码构建

前置条件：安装 Xcode（或其命令行工具），本仓库使用其自带的 `swiftc` 编译。

```bash
./build.sh        # 构建 build/文件整理.app（通用二进制 + 玻璃图标 + ad-hoc 签名）
./build.sh test   # 先运行 headless 自测
```

- 图标说明：首次构建会用系统 QuickLook 将 `Assets/icon-glass.svg` 渲染为 1024px PNG 并透明化打包；产物缓存于 `build/icon.png` 与 `build/icon-cache/`，源文件不变时后续构建直接复用
- 若无法使用 QuickLook，删除 `Assets/icon-glass.svg` 后构建即可跳过图标

## 开源协议

 [MIT License](LICENSE)