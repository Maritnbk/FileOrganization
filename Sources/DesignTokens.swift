import SwiftUI

/// 界面尺寸与字体常量。
///
/// 全部取自 ui 视觉稿（`docs/ui/`）与 macOS 8pt 网格，集中在这里是为了：
/// 改一个数就能整体调比例，而不是在 700 行视图代码里逐个找 `.padding(6)`。
///
/// 注意：这里只有「视觉」常量。颜色一律走语义色（`.primary` / `.secondary` /
/// `Color(nsColor: .separatorColor)` / `Color.accentColor`），不写十六进制 ——
/// 否则深色模式要维护两套。
enum Metric {
    /// 内容区左右边距（与 Form(.grouped) 的卡片内缩一致，控制台靠它对齐卡片）。
    static let windowPadding: CGFloat = 20
    /// 卡片之间的留白。
    static let cardSpacing: CGFloat = 6
    /// 卡片内部横向留白。
    static let cardPadding: CGFloat = 14
    /// 步骤编号徽章直径。
    static let badgeSize: CGFloat = 22
    /// 步骤正文相对编号徽章的缩进（徽章 22 + 间距 12）。
    static let stepIndent: CGFloat = 34
    /// 规则表「查找」列固定宽度。
    static let findColumn: CGFloat = 200
    /// 规则表「Aa」列宽度。
    static let caseColumn: CGFloat = 36
    /// 规则表删除按钮列宽度。
    static let deleteColumn: CGFloat = 20
    /// 卡片圆角。
    static let cardRadius: CGFloat = 9
    /// 底部状态栏高度。
    static let barHeight: CGFloat = 56
    /// 日志控制台的最小高度。
    static let consoleMinHeight: CGFloat = 100
}

enum Typography {
    static let folderTitle = Font.system(size: 14, weight: .semibold)
    static let path = Font.system(size: 11)
    static let sectionLabel = Font.system(size: 11, weight: .semibold)
    static let stepTitle = Font.system(size: 13, weight: .semibold)
    static let stepSubtitle = Font.system(size: 10.5)
    static let consoleTitle = Font.system(size: 11, weight: .semibold)
    static let consoleMeta = Font.system(size: 10.5)
    static let consoleLine = Font.system(size: 10.5, design: .monospaced)
    static let statusTitle = Font.system(size: 11.5, weight: .semibold)
    static let statusDetail = Font.system(size: 10)
}

/// 结构色：「页面底色」与「卡片底色」。
///
/// 为什么不用 `windowBackgroundColor` / `textBackgroundColor`：它们在两套外观下取值冲突
/// （浅色都是纯白 → 卡片和页面糊成一片；深色都是 #1E1E1E → 同上）。
/// 这里显式给出一对在两种外观下都能分辨的取值，观感对齐 macOS 分组表单：
/// 浅色 = 浅灰页面 + 白卡片，深色 = 近黑页面 + 稍亮的卡片。
/// 其余颜色（文字、分隔线、强调色）仍全部走语义色。
enum Palette {
    static let page = Color(nsColor: NSColor(name: "pageBackground") { appearance in
        appearance.isDark
            ? NSColor(srgbRed: 0.118, green: 0.118, blue: 0.118, alpha: 1)   // #1E1E1E
            : NSColor(srgbRed: 0.949, green: 0.949, blue: 0.953, alpha: 1)   // #F2F2F3
    })

    static let card = Color(nsColor: NSColor(name: "cardBackground") { appearance in
        appearance.isDark
            ? NSColor(srgbRed: 0.169, green: 0.169, blue: 0.176, alpha: 1)   // #2B2B2D
            : NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)               // #FFFFFF
    })
}

private extension NSAppearance {
    var isDark: Bool {
        bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }
}
