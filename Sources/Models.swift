import Foundation

/// 一条重命名规则：把文件名中的 `find` 替换为 `replaceWith`。
/// 无预设规则；用户添加的规则会被序列化保存，重启后保留。
struct RenameRule: Identifiable, Equatable, Codable {
    var id = UUID()
    var find: String
    var replaceWith: String
    var ignoreCase: Bool = true
}

/// 整理参数（对应三个工作流步骤的可配置项）。
struct OrganizeOptions {
    var source: URL                             // 源文件夹
    var moveEnabled: Bool = true                // 步骤① 移动文件
    var moveDestination: URL? = nil             // 移动目标；nil = 提到源文件夹根目录
    var moveFoldersToo: Bool = false            // 高级：同时移动文件夹（还原 Automator 原行为）
    var renameEnabled: Bool = true              // 步骤② 重命名
    var renameRules: [RenameRule] = []          // 重命名规则列表
    var renameIncludeExtensions: Bool = false   // 是否连扩展名一起替换
    var renameUppercase: Bool = false           // 是否把文件名中的字母转为大写
    var deleteEmptyEnabled: Bool = true         // 步骤③ 删除空文件夹
}

/// 执行结果统计。
struct OrganizeResult {
    var moved = 0
    var renamed = 0
    var deletedEmptyFolders = 0
    var skipped: [String] = []

    var summary: String {
        var s = "完成：移动 \(moved) 项，重命名 \(renamed) 项，删除空文件夹 \(deletedEmptyFolders) 个"
        if !skipped.isEmpty { s += "，跳过 \(skipped.count) 项（见日志）" }
        return s
    }
}

enum OrganizeError: LocalizedError {
    case sourceMissing(String)
    case destinationMissing(String)

    var errorDescription: String? {
        switch self {
        case .sourceMissing(let p): return "源文件夹不存在：\(p)"
        case .destinationMissing(let p): return "移动目标文件夹不存在：\(p)"
        }
    }
}