import Foundation

// 文件整理 - 测试夹具（仅声明，无顶层语句）
//
// 说明：Swift 只允许名为 main.swift 的文件包含顶层语句，
// 因此断言框架与测试函数留在 Tests/main.swift，纯辅助代码放这里。

/// 一个自清理的临时目录沙箱。
/// 用 defer 保证断言失败（early return）或抛错时也会清理，
/// 避免现有测试「末尾手动 removeItem」在提前退出时漏删。
struct Sandbox {
    let root: URL

    init(_ label: String) {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("fileorganizer-test-\(label)-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func url(_ relative: String) -> URL {
        root.appendingPathComponent(relative)
    }

    @discardableResult
    func mkdir(_ relative: String) -> URL {
        let u = url(relative)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    @discardableResult
    func write(_ relative: String, _ contents: String = "x") -> URL {
        let u = url(relative)
        try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try? contents.write(to: u, atomically: true, encoding: .utf8)
        return u
    }

    func symlink(_ relative: String, to target: URL) {
        let u = url(relative)
        try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try? FileManager.default.createSymbolicLink(at: u, withDestinationURL: target)
    }

    /// 大小写敏感地列出目录条目（APFS 默认大小写不敏感，fileExists 区分不了 abc/ABC）。
    func names(_ relative: String = "") -> Set<String> {
        let dir = relative.isEmpty ? root : url(relative)
        let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return Set(items.map { $0.lastPathComponent })
    }

    func exists(_ relative: String) -> Bool {
        FileManager.default.fileExists(atPath: url(relative).path)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: root)
    }
}

/// 引擎日志静音版，避免测试输出被日志淹没。
///
/// `trashDeletions: false`：测试进程没有废纸篓访问权限（`trashItem` 会报
/// "couldn't be moved to the trash because you don't have permission"），
/// 而且测试也不该往用户废纸篓里丢临时目录。废纸篓路径由 `test20` 单独覆盖。
func quietEngine(trash: Bool = false) -> OrganizerEngine {
    OrganizerEngine(log: { _ in }, trashDeletions: trash)
}

/// 收集引擎日志，供断言检查「提示信息是否说人话」。
///
/// `@unchecked Sendable` + 锁：引擎的日志闭包是 `@Sendable`，可能被后台线程调用
/// （`OrganizerEngine.stream` 就是这么用的），这里必须真的线程安全。
final class LogCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    var lines: [String] {
        lock.lock(); defer { lock.unlock() }
        return storage
    }

    func engine(trash: Bool = false) -> OrganizerEngine {
        OrganizerEngine(log: { [weak self] line in
            guard let self else { return }
            self.lock.lock()
            self.storage.append(line)
            self.lock.unlock()
        }, trashDeletions: trash)
    }

    var text: String { lines.joined(separator: "\n") }

    func contains(_ needle: String) -> Bool { text.contains(needle) }
}

/// 线程安全的计数器。
///
/// 用来做「第 N 次查询时取消」这种确定性测试：引擎每执行一个操作前查一次取消信号，
/// 计数器自增到阈值后返回 true，于是「正好做完 N 个操作就停」可被精确断言，
/// 不依赖 sleep 或时序巧合。
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    /// 自增并返回自增后的值。
    @discardableResult
    func bump() -> Int {
        lock.lock(); defer { lock.unlock() }
        value += 1
        return value
    }

    var count: Int {
        lock.lock(); defer { lock.unlock() }
        return value
    }
}

/// 收集 `OrganizerEngine.stream` 抛出的事件，供断言检查事件顺序与终态。
final class EventCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [EngineEvent] = []

    var events: [EngineEvent] {
        lock.lock(); defer { lock.unlock() }
        return storage
    }

    func append(_ event: EngineEvent) {
        lock.lock()
        storage.append(event)
        lock.unlock()
    }
}
