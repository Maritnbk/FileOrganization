import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// iconprocess：把渲染出的 SVG PNG 处理成 App 图标成品。
// 1) 先铺不透明白底，再叠 SVG 渲染图（sips 回退会保留半透明玻璃层，Finder 会透出灰底）；
// 2) 按圆角矩形（macOS 图标外形）把外部像素 Alpha 清 0；
// 3) 输出带透明通道的 PNG。
//
// 用法: iconprocess <输入.png> <输出.png> [原点x 原点y 宽 高 圆角]  (默认 12 12 1000 1000 226，1024 画布)

let args = CommandLine.arguments
guard args.count >= 3 else {
    print("用法: iconprocess <输入> <输出> [ox oy 宽 高 圆角]")
    exit(2)
}
let inPath = args[1]
let outPath = args[2]
let nums = args.dropFirst(3).compactMap { Double($0) }
let (ox, oy, w, h, r) = nums.count == 5
    ? (nums[0], nums[1], nums[2], nums[3], nums[4])
    : (12.0, 12.0, 1000.0, 1000.0, 226.0)

guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: inPath) as CFURL, nil),
      let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
    print("FAIL: 无法读取输入图片")
    exit(1)
}
let W = img.width
let H = img.height

let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8,
                    bytesPerRow: W * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
ctx.draw(img, in: CGRect(x: 0, y: 0, width: W, height: H))
let data = ctx.data!.assumingMemoryBound(to: UInt8.self)

func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double { min(max(v, lo), hi) }

/// 圆角矩形“内部”判定：先看是否落在中间矩形带，再看角部是否在圆弧内。
func insideRoundedRect(_ fx: Double, _ fy: Double) -> Bool {
    let mx = fx - ox
    let my = fy - oy
    if mx >= r && mx <= w - r { return my >= 0 && my <= h }   // 上下行程
    if my >= r && my <= h - r { return mx >= 0 && mx <= w }   // 左右行程
    // 角部：距离圆弧中心 (ox+r/ox+w-r, oy+r/oy+h-r) 是否 ≤ r
    let cx = mx < r ? r : (mx > w - r ? w - r : mx)
    let cy = my < r ? r : (my > h - r ? h - r : my)
    let dx = mx - cx
    let dy = my - cy
    return dx * dx + dy * dy <= r * r
}

// CG 坐标原点在左下；PNG 行序从上到下。逐像素判断。
var cleared = 0
for y in 0..<H {
    let fy = Double(y)
    for x in 0..<W {
        let fx = Double(x)
        if insideRoundedRect(fx, fy) { continue }
        let i = (y * W + x) * 4
        data[i] = 0; data[i+1] = 0; data[i+2] = 0; data[i+3] = 0
        cleared += 1
    }
}

let outImg = ctx.makeImage()!
let outURL = URL(fileURLWithPath: outPath) as CFURL
guard let dest = CGImageDestinationCreateWithURL(outURL, UTType.png.identifier as CFString, 1, nil) else {
    print("FAIL: 无法创建输出")
    exit(1)
}
CGImageDestinationAddImage(dest, outImg, nil)
guard CGImageDestinationFinalize(dest) else {
    print("FAIL: 写入输出失败")
    exit(1)
}
print("OK: \(W)x\(H)，圆角外清除 \(cleared) 像素 → \(outPath)")
