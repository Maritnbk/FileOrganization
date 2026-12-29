import SwiftUI
import AppKit

// MARK: - Furrow 主题令牌
//
// 与 v2 的 Furrow · 工作底稿 保持同一套视觉语言：
// 暖纸底、墨色字、橘色主操作、绿墨水状态、极细分隔线。
// 原生端用 sRGB 近似 oklch 色值，保证 SwiftUI / AppKit 都能直接使用。

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        let red, green, blue, alpha: UInt64
        switch cleaned.count {
        case 6:
            red = (value >> 16) & 0xFF
            green = (value >> 8) & 0xFF
            blue = value & 0xFF
            alpha = 0xFF
        case 8:
            red = (value >> 24) & 0xFF
            green = (value >> 16) & 0xFF
            blue = (value >> 8) & 0xFF
            alpha = value & 0xFF
        default:
            red = 0; green = 0; blue = 0; alpha = 0xFF
        }
        self.init(.sRGB,
                  red: Double(red) / 255.0,
                  green: Double(green) / 255.0,
                  blue: Double(blue) / 255.0,
                  opacity: Double(alpha) / 255.0)
    }
}

enum Palette {
    // 纸面
    static let paper = Color(hex: "F5F1EA")
    static let paper2 = Color(hex: "FFFDFA")
    static let paper3 = Color(hex: "E9E4D9")
    static let sheet = Color(hex: "FEFDFA")

    // 墨色
    static let ink = Color(hex: "14110F")
    static let ink2 = Color(hex: "2C2825")
    static let muted = Color(hex: "58514C")

    // 分隔线
    static let rule = Color(hex: "DBD7CE")
    static let ruleSoft = Color(hex: "E9E4DB")
    static let grid = Color(hex: "E2DDD4")
    static let gridStrong = Color(hex: "D3CDC1")

    // 主操作与焦点
    static let accent = Color(hex: "FC6B33")
    static let accentInk = Color(hex: "14110F")
    static let accentSoft = Color(hex: "FED8C4")
    static let focus = Color(hex: "D84A00")

    // 绿墨水
    static let green = Color(hex: "246E3A")
    static let greenSoft = Color(hex: "D3EDD7")
    static let success = green

    // 状态
    static let danger = Color(hex: "BE2323")
    static let dangerSoft = Color(hex: "F8DEDA")
    static let warning = Color(hex: "9A5A16")
    static let warningSoft = Color(hex: "F6E7C8")

    // 辅助色
    static let contour = Color(hex: "A67C5C")
    static let water = Color(hex: "628699")
    static let hedge = Color(hex: "337344")

    // AppKit 窗口底色（与 paper 一致）
    static let paperNS = NSColor(srgbRed: 245.0 / 255.0, green: 241.0 / 255.0, blue: 234.0 / 255.0, alpha: 1)
}

enum Metric {
    static let windowMinWidth: CGFloat = 1040
    static let windowMinHeight: CGFloat = 720
    static let windowDefaultWidth: CGFloat = 1280
    static let windowDefaultHeight: CGFloat = 900

    static let windowPadding: CGFloat = 24
    static let topPadding: CGFloat = 16
    static let bottomPadding: CGFloat = 18
    static let workspaceGap: CGFloat = 12
    static let splitterWidth: CGFloat = 7
    static let leftPaneMinWidth: CGFloat = 372
    static let rightPaneMinWidth: CGFloat = 460

    static let panelRadius: CGFloat = 10
    static let sheetRadius: CGFloat = 10
    static let sheetTopRuleHeight: CGFloat = 8
    static let fieldRadius: CGFloat = 6
    static let controlRadius: CGFloat = 6
    static let buttonRadius: CGFloat = 8

    static let panelPadding: CGFloat = 16
    static let sheetPadding: CGFloat = 22
    static let controlHeight: CGFloat = 34
    static let buttonHeight: CGFloat = 40
    static let primaryButtonHeight: CGFloat = 42
    static let ruleFieldHeight: CGFloat = 30
    static let stepNumberSize: CGFloat = 26
    static let stepIndent: CGFloat = 38

    static let switchWidth: CGFloat = 34
    static let switchHeight: CGFloat = 20
    static let switchKnob: CGFloat = 14
    static let checkSize: CGFloat = 16

    static let planListMaxHeight: CGFloat = 320
    static let logListMaxHeight: CGFloat = 92
    static let logMinHeight: CGFloat = 96
    static let logDefaultHeight: CGFloat = 132
    static let logMaxHeight: CGFloat = 360
    static let logSplitterHeight: CGFloat = 12
}

enum Typography {
    // 字体族在 Resources/Fonts 中随 App 一起分发（Red Hat，SIL OFL）。
    static func display(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        .custom("Red Hat Display", size: size).weight(weight)
    }

    static func body(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .custom("Red Hat Text", size: size).weight(weight)
    }

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .custom("Red Hat Mono", size: size).weight(weight)
    }

    // 品牌与页面
    static let brandTitle = display(25, .semibold)
    static let brandSubtitle = mono(10.5, .medium)
    static let appTitle = display(20, .semibold)
    static let appSubtitle = mono(10.5)
    static let pageTitle = display(20, .semibold)
    static let pageSubtitle = body(11.5)

    // 左栏工作底稿
    static let panelTitle = display(20, .semibold)
    static let panelNote = mono(10.5)
    static let sectionLabel = mono(10.5, .medium)
    static let sectionCount = mono(10.5)
    static let fieldLabel = mono(10.5)
    static let fieldValue = mono(11)
    static let link = body(11.5, .medium)
    static let stepIndex = mono(10.5, .medium)
    static let stepTitle = body(14, .semibold)
    static let stepSubtitle = body(11.5)
    static let bodyText = body(12.5)
    static let bodyStrong = body(12.5, .semibold)
    static let small = body(11.5)
    static let micro = body(10.5)
    static let button = body(12.5, .medium)
    static let checkbox = body(11.5)
    static let footnote = body(10.5)
    static let input = mono(11)

    // 右栏纸面
    static let sheetTitle = display(36, .semibold)
    static let sheetSubtitle = body(12.5)
    static let badgeNumber = display(44, .semibold)
    static let badgeUnit = mono(10.5)
    static let statValue = display(21, .semibold)
    static let statLabel = mono(10.5)
    static let rowIndex = mono(10)
    static let rowTitle = body(12.5, .medium)
    static let rowSubtitle = mono(10)
    static let rowTag = mono(10)
    static let log = mono(10.5)
    static let statusTitle = body(12, .semibold)
    static let statusDetail = mono(10.5)
}
