#!/bin/bash
# ============================================================
# 文件整理 - 一键构建脚本
# 用法：./build.sh        （构建 app）
#       ./build.sh test   （先跑 headless 自测，再构建 app）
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

TOOLCHAIN="/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin"
SDK="/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
SWIFTC="$TOOLCHAIN/swiftc"
LIPO="$TOOLCHAIN/lipo"

BUILD_DIR="build"
OUT_APP="$BUILD_DIR/$APP_NAME.app"
MODCACHE="$BUILD_DIR/.modcache"
TMP_BIN="$BUILD_DIR/.bin"
MIN_MACOS="14.0"

mkdir -p "$BUILD_DIR" "$MODCACHE" "$TMP_BIN"
rm -rf "$OUT_APP"
mkdir -p "$OUT_APP/Contents/MacOS" "$OUT_APP/Contents/Resources"

COMMON_ARGS=(
  -O
  -sdk "$SDK"
  -module-cache-path "$MODCACHE"
)

echo "==> 编译 arm64 版本…"
"$SWIFTC" "${COMMON_ARGS[@]}" \
  -parse-as-library \
  -target "arm64-apple-macosx$MIN_MACOS" \
  Sources/Models.swift Sources/Engine.swift Sources/AppMain.swift \
  -o "$TMP_BIN/arm64"

echo "==> 编译 x86_64 版本…"
"$SWIFTC" "${COMMON_ARGS[@]}" \
  -parse-as-library \
  -target "x86_64-apple-macosx$MIN_MACOS" \
  Sources/Models.swift Sources/Engine.swift Sources/AppMain.swift \
  -o "$TMP_BIN/x86_64"

echo "==> 合并为通用二进制…"
"$LIPO" -create "$TMP_BIN/arm64" "$TMP_BIN/x86_64" -output "$OUT_APP/Contents/MacOS/$EXEC_NAME"

echo "==> 生成 App 图标（macOS 26 玻璃质感）…"
# 图标缓存：首次（或 SVG/后处理工具变化时）才重新生成，之后直接复用
ICON_PNG_OUT="$BUILD_DIR/icon.png"
ICON_CACHE_DIR="$BUILD_DIR/icon-cache"
ICON_CACHE_ICNS="$ICON_CACHE_DIR/$ICON_NAME.icns"
ICON_KEY_FILE="$ICON_CACHE_DIR/inputs.sha256"
ICON_TOOL_SRC="Tools/iconprocess.swift"
if [[ -f "$ICON_SRC" ]]; then
  # 输入指纹：图标 SVG + 后处理工具源码（任一变化 → 重新生成）
  FP="$( { shasum -a 256 "$ICON_SRC" "$ICON_TOOL_SRC"; } | shasum -a 256 | awk '{print $1}' )"
  NEED_ICON=1
  if [[ -f "$ICON_CACHE_ICNS" && -f "$ICON_PNG_OUT" && -f "$ICON_KEY_FILE" ]] \
     && [[ "$(cat "$ICON_KEY_FILE" 2>/dev/null)" == "$FP" ]]; then
    NEED_ICON=0
  fi
  if [[ "$NEED_ICON" -eq 1 ]]; then
    echo "    （图标源有变化或首次构建：重新生成…）"
    ICON_PNG_TMP="$BUILD_DIR/.icon-master.png"
    ICON_TOOL_TMP="$BUILD_DIR/.iconprocess"
    rm -f "$ICON_PNG_TMP" "$ICON_TOOL_TMP"
    # 编译图标后处理工具（清掉 qlmanage 渲染的不透明白底，按图标外形做透明圆角）
    "$SWIFTC" "${COMMON_ARGS[@]}" \
      -target "arm64-apple-macosx$MIN_MACOS" \
      Tools/iconprocess.swift -o "$ICON_TOOL_TMP" >/dev/null 2>&1
    qlmanage -t -s 1024 -o "$BUILD_DIR" "$ICON_SRC" >/dev/null 2>&1
    "$ICON_TOOL_TMP" "$BUILD_DIR/$(basename "$ICON_SRC").png" "$ICON_PNG_TMP" 12 12 1000 1000 226
    ICONSET_TMP="$BUILD_DIR/.$ICON_NAME.iconset"
    rm -rf "$ICONSET_TMP"
    mkdir -p "$ICONSET_TMP"
    make_icon() { # size label
      sips -z "$1" "$1" "$ICON_PNG_TMP" --out "$ICONSET_TMP/$2" >/dev/null
    }
    make_icon 16  icon_16x16.png
    make_icon 32  icon_16x16@2x.png
    make_icon 32  icon_32x32.png
    make_icon 64  icon_32x32@2x.png
    make_icon 128 icon_128x128.png
    make_icon 256 icon_128x128@2x.png
    make_icon 256 icon_256x256.png
    make_icon 512 icon_256x256@2x.png
    make_icon 512 icon_512x512.png
    make_icon 1024 icon_512x512@2x.png
    mkdir -p "$ICON_CACHE_DIR"
    iconutil -c icns "$ICONSET_TMP" -o "$ICON_CACHE_ICNS"
    cp "$ICON_PNG_TMP" "$ICON_PNG_OUT"   # 同时产出 icon.png 成品
    echo "$FP" > "$ICON_KEY_FILE"
    rm -f "$ICON_PNG_TMP" "$ICON_TOOL_TMP"
    rm -rf "$ICONSET_TMP"
  else
    echo "    （复用缓存：图标源未变化，跳过重新生成）"
  fi
  cp "$ICON_CACHE_ICNS" "$OUT_APP/Contents/Resources/$ICON_NAME.icns"
  echo "    图标：$OUT_APP/Contents/Resources/$ICON_NAME.icns"
  echo "    icon.png：$ICON_PNG_OUT"
else
  echo "    警告：未找到 $ICON_SRC，跳过图标"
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
	<string>1.0</string>
	<key>CFBundleVersion</key>
	<string>1</string>
	<key>LSApplicationCategoryType</key>
	<string>public.app-category.utilities</string>
	<key>LSMinimumSystemVersion</key>
	<string>$MIN_MACOS</string>
	<key>CFBundleIconFile</key>
	<string>$ICON_NAME</string>
	<key>NSHighResolutionCapable</key>
	<true/>
</dict>
</plist>
PLIST

echo "==> Ad-hoc 签名…"
codesign --force -s - "$OUT_APP"

echo "==> 完成：$OUT_APP"
echo "    可执行文件：$(file "$OUT_APP/Contents/MacOS/$EXEC_NAME" | sed 's/.*: //')"

if [[ "${1:-}" == "test" ]]; then
  echo "==> 编译并运行 headless 自测…"
  "$SWIFTC" "${COMMON_ARGS[@]}" \
    -target "arm64-apple-macosx$MIN_MACOS" \
    Tests/main.swift Sources/Models.swift Sources/Engine.swift \
    -o "$BUILD_DIR/self-test"
  "$BUILD_DIR/self-test"
  echo "==> 自测通过 ✔"
fi

# 清理中间产物（保留 icon.png 与 icon-cache 缓存，供下次构建复用）
rm -rf "$TMP_BIN" "$MODCACHE"
rm -f "$BUILD_DIR/$(basename "$ICON_SRC").png" "$BUILD_DIR/self-test"
echo "==> 构建结束：$OUT_APP"