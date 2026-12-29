#!/bin/bash
# ============================================================
# 文件整理 - 一键构建脚本
# 用法：./build.sh        （构建 app）
#       ./build.sh test   （先跑 headless 自测，再构建 app）
#       VERSION=1.2.3 BUILD_NUMBER=42 ./build.sh   （覆盖版本号）
# 产物：build/文件整理.app
# 图标：Assets/icon-glass.svg（macOS 26 玻璃质感图标，QuickLook 渲染 + iconprocess 透明化）
# ============================================================
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="文件整理"
EXEC_NAME="FileOrganizer"
BUNDLE_ID="com.martin.fileorganizer"
ICON_SRC="Assets/icon-glass.svg"
ICON_NAME="AppIcon"

die() { echo "错误：$*" >&2; exit 1; }

# ---- 工具链 ----------------------------------------------------------------
# 原来这里写死 /Applications/Xcode.app，Xcode 装在别处（或只用 xcode-select
# 指到别处）的机器直接失败。现在按 DEVELOPER_DIR → xcode-select → 默认路径解析。
#
# 注意：这个 app 用了 SwiftUI 的宏（@State 等），宏插件 libSwiftUIMacros.dylib
# 只在完整 Xcode 里，而且放在 Platform 目录下、不在 toolchain 里，所以必须
# 显式给 -plugin-path。只装 CommandLineTools 的机器无法构建，会明确报错。
XCODE="${DEVELOPER_DIR:-$(xcode-select -p 2>/dev/null || echo /Applications/Xcode.app/Contents/Developer)}"
if [[ ! -d "$XCODE/Platforms/MacOSX.platform" && -d /Applications/Xcode.app/Contents/Developer ]]; then
  XCODE="/Applications/Xcode.app/Contents/Developer"
fi

SWIFTC="$XCODE/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc"
if [[ ! -x "$SWIFTC" ]]; then
  SWIFTC="$(xcrun --find swiftc 2>/dev/null || true)"
fi
[[ -n "${SWIFTC:-}" && -x "$SWIFTC" ]] || die "找不到 swiftc。请安装 Xcode，或运行：xcode-select --install"
TOOLCHAIN="$(dirname "$SWIFTC")"
LIPO="$TOOLCHAIN/lipo"
[[ -x "$LIPO" ]] || die "找不到 lipo（${LIPO}）。通用二进制需要完整 Xcode 工具链。"

SDK="$XCODE/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
if [[ ! -d "$SDK" ]]; then
  SDK="$(xcrun --sdk macosx --show-sdk-path 2>/dev/null || true)"
fi
[[ -n "${SDK:-}" && -d "$SDK" ]] || die "找不到 macOS SDK。请安装 Xcode。"

MACRO_PLUGINS="$XCODE/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins"
if [[ ! -d "$MACRO_PLUGINS" ]]; then
  die "找不到 SwiftUI 宏插件：$MACRO_PLUGINS
      这个 app 用 @State 等 SwiftUI 宏，需要完整 Xcode（约 10GB）。
      只装 CommandLineTools 是不够的：宏插件 libSwiftUIMacros.dylib 只在 Xcode 里。"
fi

BUILD_DIR="build"
OUT_APP="$BUILD_DIR/$APP_NAME.app"
MODCACHE="$BUILD_DIR/.modcache"
TMP_BIN="$BUILD_DIR/.bin"
MIN_MACOS="14.0"

# ---- 版本号 ----------------------------------------------------------------
# 以前 Info.plist 里写死 1.0 / 1，每次发版都要手改。现在从 git 推导，可用
# 环境变量覆盖：VERSION=1.2.3 BUILD_NUMBER=42 ./build.sh
# CFBundleShortVersionString 只接受点分数字，所以 v1.0.0-2-g7d56589 → 1.0.0.2。
VERSION="${VERSION:-$(git describe --tags 2>/dev/null || echo 1.0.0)}"
VERSION="$(printf '%s' "$VERSION" \
  | sed -E 's/^v//; s/-dirty$//; s/-g[0-9a-f]+$//; s/-([0-9]+)$/.\1/')"
VERSION="$(printf '%s' "$VERSION" | tr -cd '0-9.')"
VERSION="${VERSION:-1.0.0}"
BUILD_NUMBER="${BUILD_NUMBER:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
BUILD_NUMBER="$(printf '%s' "$BUILD_NUMBER" | tr -cd '0-9')"
BUILD_NUMBER="${BUILD_NUMBER:-1}"

mkdir -p "$BUILD_DIR" "$MODCACHE" "$TMP_BIN"
rm -rf "$OUT_APP"
mkdir -p "$OUT_APP/Contents/MacOS" "$OUT_APP/Contents/Resources"

COMMON_ARGS=(
  -O
  -sdk "$SDK"
  -module-cache-path "$MODCACHE"
  -plugin-path "$MACRO_PLUGINS"
)

# 某些环境（受限的 shell、部分 CI 沙箱）里 swiftc 起不来宏插件服务器，会报
#   error: external macro implementation type 'SwiftUIMacros.StateMacro'
#          could not be found for macro 'State()'
# 这不是代码问题：编译器自己的沙箱被外层沙箱挡住了。重试时加 -disable-sandbox 即可。
swiftc_compile() {
  local log="$BUILD_DIR/.swiftc.log"
  if "$SWIFTC" "$@" 2>"$log"; then
    cat "$log" >&2
    return 0
  fi
  if grep -qE "SwiftUIMacros|malformed response|sandbox_apply" "$log"; then
    echo "    提示：编译器无法启动宏插件（被外层沙箱挡住），改用 -disable-sandbox 重试…" >&2
    "$SWIFTC" -disable-sandbox "$@"
    return $?
  fi
  cat "$log" >&2
  return 1
}

echo "==> 编译 arm64 版本…"
swiftc_compile "${COMMON_ARGS[@]}" \
  -parse-as-library \
  -target "arm64-apple-macosx$MIN_MACOS" \
  Sources/Models.swift Sources/Steps.swift Sources/DesignTokens.swift Sources/Engine.swift Sources/FurrowUI.swift Sources/AppMain.swift \
  -o "$TMP_BIN/arm64"

echo "==> 编译 x86_64 版本…"
swiftc_compile "${COMMON_ARGS[@]}" \
  -parse-as-library \
  -target "x86_64-apple-macosx$MIN_MACOS" \
  Sources/Models.swift Sources/Steps.swift Sources/DesignTokens.swift Sources/Engine.swift Sources/FurrowUI.swift Sources/AppMain.swift \
  -o "$TMP_BIN/x86_64"

echo "==> 合并为通用二进制…"
"$LIPO" -create "$TMP_BIN/arm64" "$TMP_BIN/x86_64" -output "$OUT_APP/Contents/MacOS/$EXEC_NAME"

echo "==> 复制 Red Hat 字体（Furrow 主题排版）…"
if [[ -d Resources/Fonts ]]; then
  mkdir -p "$OUT_APP/Contents/Resources/Fonts"
  cp Resources/Fonts/*.ttf "$OUT_APP/Contents/Resources/Fonts/" 2>/dev/null || true
  cp Resources/Fonts/OFL.txt "$OUT_APP/Contents/Resources/Fonts/OFL.txt" 2>/dev/null || true
fi

echo "==> 生成 App 图标（macOS 26 玻璃质感）…"
# 图标缓存：首次（或 SVG/后处理工具变化时）才重新生成，之后直接复用
ICON_PNG_OUT="$BUILD_DIR/icon.png"
ICON_CACHE_DIR="$BUILD_DIR/icon-cache"
ICON_CACHE_ICNS="$ICON_CACHE_DIR/$ICON_NAME.icns"
ICON_KEY_FILE="$ICON_CACHE_DIR/inputs.sha256"
ICON_TOOL_SRC="Tools/iconprocess.swift"

# 图标是纯装饰：任何一步失败都只警告，不让整个构建失败。
# 之前 qlmanage 在无图形会话（SSH / CI）里返回 255，set -e 直接把构建打断，
# 用户只能按 README 说的「删掉 Assets/icon-glass.svg」绕过——太别扭。
build_icon() {
  local fp need=1
  # 输入指纹：图标 SVG + 后处理工具源码（任一变化 → 重新生成）
  fp="$( { shasum -a 256 "$ICON_SRC" "$ICON_TOOL_SRC"; } | shasum -a 256 | awk '{print $1}' )"
  if [[ -f "$ICON_CACHE_ICNS" && -f "$ICON_PNG_OUT" && -f "$ICON_KEY_FILE" ]] \
     && [[ "$(cat "$ICON_KEY_FILE" 2>/dev/null)" == "$fp" ]]; then
    need=0
  fi
  if [[ "$need" -eq 0 ]]; then
    echo "    （复用缓存：图标源未变化，跳过重新生成）"
    return 0
  fi

  echo "    （图标源有变化或首次构建：重新生成…）"
  local png_tmp="$BUILD_DIR/.icon-master.png"
  local tool_tmp="$BUILD_DIR/.iconprocess"
  local iconset="$BUILD_DIR/.$ICON_NAME.iconset"
  local rendered="$BUILD_DIR/$(basename "$ICON_SRC").png"
  rm -f "$png_tmp" "$tool_tmp" "$rendered"

  # 编译图标后处理工具（清掉 qlmanage 渲染的不透明白底，按图标外形做透明圆角）
  swiftc_compile "${COMMON_ARGS[@]}" \
    -target "arm64-apple-macosx$MIN_MACOS" \
    Tools/iconprocess.swift -o "$tool_tmp" >/dev/null 2>&1 \
    || { echo "    图标后处理工具编译失败"; return 1; }

  qlmanage -t -s 1024 -o "$BUILD_DIR" "$ICON_SRC" >/dev/null 2>&1 || true
  if [[ ! -f "$rendered" ]]; then
    # 无图形会话 / 受限沙箱里 qlmanage 可能返回空；sips 的 SVG 栅格化可作为后备。
    sips -s format png "$ICON_SRC" --out "$rendered" >/dev/null 2>&1 || true
  fi
  if [[ ! -f "$rendered" ]]; then
    echo "    QuickLook 与 sips 都无法渲染 SVG"
    return 1
  fi

  "$tool_tmp" "$rendered" "$png_tmp" 12 12 1000 1000 226 || return 1

  rm -rf "$iconset"
  mkdir -p "$iconset"
  local spec
  for spec in 16:icon_16x16.png 32:icon_16x16@2x.png 32:icon_32x32.png \
              64:icon_32x32@2x.png 128:icon_128x128.png 256:icon_128x128@2x.png \
              256:icon_256x256.png 512:icon_256x256@2x.png 512:icon_512x512.png \
              1024:icon_512x512@2x.png; do
    sips -z "${spec%%:*}" "${spec%%:*}" "$png_tmp" --out "$iconset/${spec#*:}" >/dev/null \
      || { echo "    sips 缩放失败：${spec#*:}"; return 1; }
  done

  mkdir -p "$ICON_CACHE_DIR"
  iconutil -c icns "$iconset" -o "$ICON_CACHE_ICNS" || { echo "    iconutil 打包失败"; return 1; }
  cp "$png_tmp" "$ICON_PNG_OUT"   # 同时产出 icon.png 成品
  echo "$fp" > "$ICON_KEY_FILE"
  rm -f "$png_tmp" "$tool_tmp" "$rendered"
  rm -rf "$iconset"
  return 0
}

if [[ -f "$ICON_SRC" ]]; then
  if build_icon; then
    cp "$ICON_CACHE_ICNS" "$OUT_APP/Contents/Resources/$ICON_NAME.icns"
    echo "    图标：$OUT_APP/Contents/Resources/$ICON_NAME.icns"
    echo "    icon.png：$ICON_PNG_OUT"
  else
    echo "    警告：图标生成失败，继续构建无自定义图标的版本（app 功能不受影响）。"
    echo "          常见原因：当前会话没有图形界面（SSH / CI），QuickLook 起不来。"
    echo "          想要图标：在有桌面的会话里构建一次，或把 build/icon.png 拖进"
    echo "          Finder「显示简介」的图标位置。"
  fi
else
  echo "    警告：未找到 ${ICON_SRC}，跳过图标"
fi

echo "==> 生成 Info.plist…"
cat > "$OUT_APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>zh_CN</string>
	<key>CFBundleDisplayName</key>
	<string>文件整理</string>
	<key>CFBundleExecutable</key>
	<string>$EXEC_NAME</string>
	<key>CFBundleIdentifier</key>
	<string>$BUNDLE_ID</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>文件整理</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>$VERSION</string>
	<key>CFBundleVersion</key>
	<string>$BUILD_NUMBER</string>
	<key>LSApplicationCategoryType</key>
	<string>public.app-category.utilities</string>
	<key>LSMinimumSystemVersion</key>
	<string>$MIN_MACOS</string>
	<key>CFBundleIconFile</key>
	<string>$ICON_NAME</string>
	<key>ATSApplicationFontsPath</key>
	<string>Fonts</string>
	<key>NSHighResolutionCapable</key>
	<true/>
</dict>
</plist>
PLIST

echo "==> Ad-hoc 签名…"
codesign --force -s - "$OUT_APP"

echo "==> 完成：$OUT_APP"
echo "    版本：${VERSION}（build ${BUILD_NUMBER}）"
echo "    可执行文件：$(file "$OUT_APP/Contents/MacOS/$EXEC_NAME" | sed 's/.*: //')"
echo "    说明：ad-hoc 签名只保证「本机构建的可运行」，没有公证。"
echo "          从别处下载后首次打开若被拦截，请右键 → 打开，或运行："
echo "          xattr -dr com.apple.quarantine \"$OUT_APP\""

if [[ "${1:-}" == "test" ]]; then
  echo "==> 编译并运行 headless 自测…"
  swiftc_compile "${COMMON_ARGS[@]}" \
    -target "arm64-apple-macosx$MIN_MACOS" \
    Tests/main.swift Tests/Support.swift Sources/Models.swift Sources/Steps.swift Sources/Engine.swift \
    -o "$BUILD_DIR/self-test"
  "$BUILD_DIR/self-test"
  echo "==> 自测通过 ✔"
fi

# 清理中间产物（保留 icon.png、icon-cache 与模块缓存，供下次构建复用；
# 删掉模块缓存会让每次构建都全量重编，没必要）
rm -rf "$TMP_BIN"
rm -f "$BUILD_DIR/$(basename "$ICON_SRC").png" "$BUILD_DIR/self-test" "$BUILD_DIR/.swiftc.log"
echo "==> 构建结束：$OUT_APP"
