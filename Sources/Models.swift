import Foundation

/// 一条重命名规则：把文件名中的 `find` 替换为 `replaceWith`。
/// 无预设规则；用户添加的规则会被序列化保存，重启后保留。
///
/// 注意语义：规则**从上到下依次应用**，每条的输出是下一条的输入（不是并列的查找替换表）。
/// 例如先 `a1 → b1` 再 `b1 → c1`，`a1.mp4` 最终会变成 `c1.mp4`。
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
    /// 用户中途点了「停止」：已完成的部分保留，未做的项目一个都没动（D10）。
    var cancelled = false
    /// 被移入废纸篓的文件夹（最终位置）。删空夹默认走废纸篓，可从这里恢复（D10）。
    var trashed: [URL] = []

    var summary: String {
        var s = cancelled ? "已停止（已完成的部分保留）：" : "完成："
        s += "移动 \(moved) 项，重命名 \(renamed) 项，删除空文件夹 \(deletedEmptyFolders) 个"
        if !skipped.isEmpty { s += "，跳过 \(skipped.count) 项（见日志）" }
        return s
    }
}

/// 步骤① 的计算结果：真正要执行的动作，以及因冲突被跳过的项目。
/// 把「跳过」变成结构化数据，才能同时进入日志、统计和预览（D5）。
///
/// 阶段 2 起 `MovePlan` 只是 `OrganizePlan` 的一个投影，保留它是为了
/// 让「只关心移动步骤」的调用方与既有测试不必依赖整套 `FileOp`。
struct MovePlan {
    var perform: [(from: URL, to: URL)] = []
    var skipped: [String] = []

    var count: Int { perform.count }
    var isEmpty: Bool { perform.isEmpty && skipped.isEmpty }
}

// MARK: - 计划（阶段 2 引入）

/// 计划中的单个文件操作。
///
/// 预览与执行**都从同一份 `[FileOp]` 出发**：`plan()` 把它格式化成文本，
/// `apply()` 把它翻译成文件系统调用。这样「预览说要做 N 件事」与
/// 「实际做了 N 件事」在结构上就不可能漂移（D6 的根因修法）。
enum FileOp: Equatable {
    case move(from: URL, to: URL)
    case rename(from: URL, to: URL)
    case removeDirectory(URL)

    /// 动作发起位置（`.removeDirectory` 为目录自身）。
    var source: URL {
        switch self {
        case .move(let from, _), .rename(let from, _): return from
        case .removeDirectory(let dir): return dir
        }
    }

    /// 动作目标位置（`.removeDirectory` 为 nil）。
    var destination: URL? {
        switch self {
        case .move(_, let to), .rename(_, let to): return to
        case .removeDirectory: return nil
        }
    }

    var isMove: Bool { if case .move = self { return true }; return false }
    var isRename: Bool { if case .rename = self { return true }; return false }
    var isRemove: Bool { if case .removeDirectory = self { return true }; return false }

    /// 预览里的一行（不含缩进）。`test12` 靠「移动：」「重命名：」「删除空文件夹：」
    /// 这三个前缀统计计划动作数，格式不可随意改动。
    var previewText: String {
        switch self {
        case .move(let from, _):
            return "移动：\(from.path)"
        case .rename(let from, let to):
            return "重命名：\(from.lastPathComponent) → \(to.lastPathComponent)"
        case .removeDirectory(let dir):
            return "删除空文件夹：\(dir.path)"
        }
    }
}

/// 一次整理的全部计划：按执行顺序排列的操作，以及因冲突/非法而跳过的项目。
struct OrganizePlan {
    var ops: [FileOp] = []
    var skipped: [String] = []

    var count: Int { ops.count }
    var isEmpty: Bool { ops.isEmpty && skipped.isEmpty }

    var moveCount: Int { ops.reduce(0) { $0 + ($1.isMove ? 1 : 0) } }
    var renameCount: Int { ops.reduce(0) { $0 + ($1.isRename ? 1 : 0) } }
    var removeCount: Int { ops.reduce(0) { $0 + ($1.isRemove ? 1 : 0) } }

    /// 执行前确认框里的文案（D10）。数字全部来自同一份 `[FileOp]`，
    /// 所以「确认框说要做 N 件事」与「实际做了 N 件事」不会漂移。
    var confirmationText: String {
        if isEmpty { return "没有需要整理的项目。" }
        var parts: [String] = []
        if moveCount > 0 { parts.append("移动 \(moveCount) 项") }
        if renameCount > 0 { parts.append("重命名 \(renameCount) 项") }
        if removeCount > 0 { parts.append("删除 \(removeCount) 个空文件夹") }
        if !skipped.isEmpty { parts.append("跳过 \(skipped.count) 项") }
        return "将" + parts.joined(separator: "、") + "。"
    }
}

// MARK: - 流式事件（阶段 2 引入，D9）

/// 引擎向 UI 汇报的事件。用 `AsyncStream` 替代「后台线程改可变数组 + 手动 flush」，
/// 让日志顺序与结束状态由语言保证，而不是靠时序巧合。
enum EngineEvent {
    case log(String)
    case preview([String])
    case finished(OrganizeResult)
}

// MARK: - 取消（阶段 3 引入，D10）

/// 跨线程的「停止」信号。
///
/// 为什么不用 `Task.cancel()`：引擎是同步的普通类，可能被 `stream` 的后台任务调用，
/// 也可能被测试直接调用，读不到「某个特定 Task」的取消状态。给一个显式令牌后，
/// 「停止」按钮只需要把它翻成 true，引擎在每个操作前看一眼即可。
final class CancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return flag
    }

    func cancel() {
        lock.lock()
        flag = true
        lock.unlock()
    }
}

/// 重命名结果不合法时的原因（D4）。
enum RenameIssue: LocalizedError {
    case empty
    case reservedName
    case illegalCharacter(String)
    case tooLong(Int)
    case becameHidden

    var errorDescription: String? {
        switch self {
        case .empty:
            return "结果为空文件名"
        case .reservedName:
            return "结果是保留名（. 或 ..）"
        case .illegalCharacter(let c):
            return "结果包含非法字符「\(c)」"
        case .tooLong(let n):
            return "结果长度 \(n) 字节，超过 255 字节上限"
        case .becameHidden:
            return "结果以「.」开头，会变成隐藏文件"
        }
    }
}

enum OrganizeError: LocalizedError {
    case sourceMissing(String)
    case destinationMissing(String)
    case invalidDestination(String)

    var errorDescription: String? {
        switch self {
        case .sourceMissing(let p): return "源文件夹不存在：\(p)"
        case .destinationMissing(let p): return "移动目标文件夹不存在：\(p)"
        case .invalidDestination(let p): return "目标文件夹不能是源文件夹的上级目录：\(p)"
        }
    }
}
