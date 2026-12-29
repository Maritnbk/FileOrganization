import SwiftUI
import AppKit

@main
struct FileOrganizerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                // Furrow 版是「左工作底稿 + 右计划纸」的横向布局，给两栏留出舒展空间。
                .frame(minWidth: Metric.windowMinWidth, minHeight: Metric.windowMinHeight)
        }
        // 默认尺寸对齐 v2 Furrow 的桌面比例；仍可自由缩放，最小尺寸见上。
        .defaultSize(width: Metric.windowDefaultWidth, height: Metric.windowDefaultHeight)
        .windowResizability(.contentMinSize)
    }
}

/// 应用级行为：关闭最后一个窗口（左上角红叉 / Cmd+W）后自动退出 App，
/// 避免残留后台进程导致 Dock 图标点击无响应。
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// 旧版本把窗口大小记成了 900×680；Furrow 版首次启动时迁移到更舒展的尺寸。
    /// 只做一次，之后尊重用户自己的缩放。
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !UserDefaults.standard.bool(forKey: "furrowWindowBootstrapped") else { return }
        DispatchQueue.main.async {
            if let window = NSApp.windows.first {
                window.setContentSize(NSSize(width: Metric.windowDefaultWidth,
                                             height: Metric.windowDefaultHeight))
                window.center()
                // 避免启动时路径输入框自动获得焦点、整段路径被系统蓝色高亮。
                window.makeFirstResponder(nil)
            }
            UserDefaults.standard.set(true, forKey: "furrowWindowBootstrapped")
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

// MARK: - 运行结果

/// 一次「预览 / 整理」的结局。
///
/// 以前这里是「往 `resultText` 里塞字符串，再由视图按 `hasPrefix("整理失败")` 猜图标」，
/// 改一个字（比如把「整理失败」改成「整理出错」）就会悄悄改掉图标和配色。
/// 现在状态是枚举、文案是它的载荷，两者不会再脱节。
enum RunOutcome: Equatable {
    case idle
    /// 需要用户先处理的事（没选源文件夹、源文件夹不存在）。
    case hint(String)
    /// 正在后台算计划。
    case preparing(String)
    case success(String)
    case stopped(String)
    /// 算完发现没有可做的事（含「全部被跳过」）。
    case nothing(String)
    case failure(String)

    var text: String {
        switch self {
        case .idle: return ""
        case .hint(let t), .preparing(let t), .success(let t),
             .stopped(let t), .nothing(let t), .failure(let t):
            return t
        }
    }

    var icon: String {
        switch self {
        case .idle: return ""
        case .hint, .nothing, .failure: return "exclamationmark.triangle"
        case .preparing: return "hourglass"
        case .success: return "checkmark.circle"
        case .stopped: return "stop.circle"
        }
    }

    var tint: Color {
        switch self {
        case .failure: return Palette.danger
        case .hint, .stopped: return Palette.warning
        case .preparing, .nothing: return Palette.muted
        case .success: return Palette.success
        case .idle: return Palette.ink
        }
    }
}

// MARK: - 应用模型

/// 最近一次计划的结构化统计。右栏的「条动作」和四个分项都来自同一份数据，
/// 数字不会因为显示位置不同而漂移。
struct PlanSummary: Equatable {
    var total = 0
    var move = 0
    var rename = 0
    var cleanup = 0
    var skipped = 0
    var hasPlan = false

    static let empty = PlanSummary()
}

@MainActor
final class AppModel: ObservableObject {
    // 目录（默认不预设，需自行选择；选择结果写入 UserDefaults，下次启动自动回显）
    @Published var sourcePath: String {
        didSet {
            UserDefaults.standard.set(sourcePath, forKey: "selectedSourcePath")
            invalidatePreview()
        }
    }
    @Published var useSameDestination = true {
        didSet { invalidatePreview() }
    }
    @Published var destinationPath: String {
        didSet {
            UserDefaults.standard.set(destinationPath, forKey: "selectedDestinationPath")
            invalidatePreview()
        }
    }

    // 步骤开关
    @Published var moveEnabled = true { didSet { invalidatePreview() } }
    @Published var moveFoldersToo = false { didSet { invalidatePreview() } }
    @Published var renameEnabled = true { didSet { invalidatePreview() } }
    @Published var renameIncludeExtensions = false { didSet { invalidatePreview() } }
    @Published var renameUppercase = false { didSet { invalidatePreview() } }
    @Published var deleteEmptyEnabled = true { didSet { invalidatePreview() } }
    /// 删空夹时走废纸篓而不是直接抹掉（D10）。默认开启：误删空文件夹也能拖回来。
    @Published var deleteToTrash = true

    // 重命名规则（无预设；添加后自动保存，重启保留）
    @Published var rules: [RenameRule] {
        didSet {
            if let data = try? JSONEncoder().encode(rules) {
                UserDefaults.standard.set(data, forKey: Self.rulesKey)
            }
            invalidatePreview()
        }
    }

    // 运行状态
    @Published var isRunning = false
    /// 已点「停止」，等引擎在下一个操作前收尾（D10）。
    @Published var isStopping = false
    @Published var logs: [String] = []
    /// 本次运行的结局（状态 + 文案），视图据此决定图标与配色。
    @Published var outcome: RunOutcome = .idle
    @Published var showWarningForMissingSource = false

    // 执行前确认（D10）：文案来自 makePlan，用户看到的就是将要发生的事。
    @Published var showConfirm = false
    @Published var confirmMessage = ""

    // Furrow 工作底稿：计划清单、统计与执行进度。
    // planLines 来自引擎的同一份计划文本；即使开始整理后 logs 被清空，
    // 右栏仍保留用户确认过的那份动作清单。
    @Published var planLines: [String] = []
    @Published var planSummary = PlanSummary.empty
    @Published var progressDone = 0
    @Published var progressTotal = 0
    @Published var lastRunWasDry = false

    private let fm = FileManager.default
    private var cancellation: CancellationToken?
    private var runTask: Task<Void, Never>?
    /// 正在后台算计划（大文件夹里遍历整棵树要几秒），挡住重复点击。
    @Published private(set) var isPreparingPlan = false

    var isBusy: Bool { isRunning || isPreparingPlan }

    init() {
        // 读取上次选择（默认空 = 未预设）
        sourcePath = UserDefaults.standard.string(forKey: "selectedSourcePath") ?? ""
        destinationPath = UserDefaults.standard.string(forKey: "selectedDestinationPath") ?? ""
        // 读取上次保存的重命名规则（默认空 = 无预设）
        rules = Self.loadRules()
    }

    private static let rulesKey = "renameRules"

    private static func loadRules() -> [RenameRule] {
        guard let data = UserDefaults.standard.data(forKey: rulesKey),
              let decoded = try? JSONDecoder().decode([RenameRule].self, from: data) else {
            return []
        }
        return decoded
    }

    var sourceIsEmpty: Bool {
        sourcePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var sourceExists: Bool {
        !sourceIsEmpty && fm.fileExists(atPath: sourcePath)
    }

    var sourceURL: URL { URL(fileURLWithPath: sourcePath) }

    var destinationURL: URL? {
        useSameDestination ? nil : (destinationPath.isEmpty ? nil : URL(fileURLWithPath: destinationPath))
    }

    /// 切换「与源文件夹相同」：取消勾选时自动以源路径作为起点，方便直接改成其它文件夹。
    func setUseSameDestination(_ same: Bool) {
        useSameDestination = same
        if !same && destinationPath.isEmpty {
            destinationPath = sourcePath
        }
    }

    func options() -> OrganizeOptions {
        OrganizeOptions(
            source: sourceURL,
            moveEnabled: moveEnabled,
            moveDestination: moveEnabled ? destinationURL : nil,
            moveFoldersToo: moveFoldersToo,
            renameEnabled: renameEnabled,
            renameRules: rules,
            renameIncludeExtensions: renameIncludeExtensions,
            renameUppercase: renameUppercase,
            deleteEmptyEnabled: deleteEmptyEnabled
        )
    }

    // MARK: - 计划清单与统计

    /// 清空右栏的计划、日志与进度。仅在空闲时允许，避免把正在执行的记录抹掉。
    func clearPreview() {
        guard !isBusy else { return }
        planLines = []
        planSummary = .empty
        progressDone = 0
        progressTotal = 0
        logs = []
        outcome = .idle
        lastRunWasDry = false
    }

    /// 设置一变，上次的预览就不再代表当前将要发生的事。清掉旧计划，
    /// 让用户重新预览；这比继续展示一份过期数字更安全。
    private func invalidatePreview() {
        guard !isBusy else { return }
        guard planSummary.hasPlan || !planLines.isEmpty || !logs.isEmpty else { return }
        clearPreview()
    }

    private func applyPlan(_ plan: OrganizePlan, lines: [String]) {
        planLines = lines
        planSummary = PlanSummary(
            total: plan.ops.count + plan.skipped.count,
            move: plan.moveCount,
            rename: plan.renameCount,
            cleanup: plan.removeCount,
            skipped: plan.skipped.count,
            hasPlan: true
        )
        progressDone = 0
        progressTotal = planSummary.total
    }

    /// 干跑预览事件只给出排版后的行；从同一份文本里还原统计，
    /// 与 planWithPreview 的字段口径保持一致（总数 = 动作 + 跳过）。
    private func applyPreviewLines(_ lines: [String]) {
        let trimmed = lines.map { $0.trimmingCharacters(in: .whitespaces) }
        let moves = trimmed.filter { $0.hasPrefix("移动：") }.count
        let renames = trimmed.filter { $0.hasPrefix("重命名：") }.count
        let cleanups = trimmed.filter { $0.hasPrefix("删除空文件夹：") }.count
        let skipped = trimmed.filter { $0.hasPrefix("⚠ 将") }.count
        planLines = lines
        planSummary = PlanSummary(
            total: moves + renames + cleanups + skipped,
            move: moves,
            rename: renames,
            cleanup: cleanups,
            skipped: skipped,
            hasPlan: true
        )
        progressDone = 0
        progressTotal = planSummary.total
    }

    func pickSource() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "选择源文件夹"
        panel.message = "选择要整理的文件夹"
        if let url = runPanel(panel) {
            sourcePath = url.path
            showWarningForMissingSource = !fm.fileExists(atPath: sourcePath)
        }
    }

    func pickDestination() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "选择移动目标文件夹"
        panel.message = "选择文件移动到的目标文件夹"
        if let url = runPanel(panel) {
            destinationPath = url.path
        }
    }

    private func runPanel(_ panel: NSOpenPanel) -> URL? {
        panel.runModal() == .OK ? panel.url : nil
    }

    /// 「开始整理」按钮：先算一份计划给用户确认，确认后才真正动手（D10）。
    ///
    /// 计划在后台算：大文件夹里 `makePlan` 要遍历整棵树，放主线程会卡住界面。
    func requestRun() {
        guard !isRunning, !isPreparingPlan else { return }
        guard !sourceIsEmpty else {
            outcome = .hint("请先选择源文件夹")
            return
        }
        showWarningForMissingSource = !sourceExists
        guard sourceExists else {
            outcome = .hint("源文件夹不存在")
            return
        }

        let opts = options()
        isPreparingPlan = true
        logs = []
        planLines = []
        planSummary = .empty
        progressDone = 0
        progressTotal = 0
        outcome = .preparing("正在检查将要整理的内容…")

        Task.detached(priority: .userInitiated) {
            let engine = OrganizerEngine()
            // 注意：这里的 planResult 是 Result，不要和 AppModel.outcome（RunOutcome）混为一谈。
            let planResult: Result<(plan: OrganizePlan, lines: [String]), Error>
            do {
                planResult = .success(try engine.planWithPreview(opts))
            } catch {
                planResult = .failure(error)
            }
            await MainActor.run {
                self.isPreparingPlan = false
                switch planResult {
                case .success(let preview):
                    let plan = preview.plan
                    self.applyPlan(plan, lines: preview.lines)
                    self.confirmMessage = plan.confirmationText
                    if plan.isEmpty {
                        self.outcome = .nothing("没有需要整理的项目")
                        self.logs = ["没有需要整理的项目：按当前设置，源文件夹里没有可移动、可改名或可清理的内容。"]
                    } else if plan.ops.isEmpty {
                        // 全是被跳过的项目：没什么要确认的，但必须把原因说清楚，
                        // 否则用户只看到「没有需要整理的项目」，不知道是撞名还是规则写错了。
                        self.outcome = .nothing("没有可执行的项目（\(plan.skipped.count) 项被跳过）")
                        self.logs = ["没有可执行的项目，以下 \(plan.skipped.count) 项被跳过："]
                            + plan.skipped
                    } else {
                        self.outcome = .idle
                        self.showConfirm = true
                    }
                case .failure(let error):
                    self.planLines = []
                    self.planSummary = .empty
                    self.progressDone = 0
                    self.progressTotal = 0
                    self.outcome = .failure("整理失败：\(error.localizedDescription)")
                    self.logs = ["错误：\(error.localizedDescription)"]
                }
            }
        }
    }

    func run(dry: Bool) {
        guard !isRunning else { return }
        guard !sourceIsEmpty else {
            outcome = .hint("请先选择源文件夹")
            return
        }
        let opts = options()
        let dryRun = dry
        lastRunWasDry = dryRun
        let token = CancellationToken()
        cancellation = token
        isRunning = true
        isStopping = false
        outcome = .idle
        logs = []
        progressDone = 0
        if dryRun {
            planLines = []
            planSummary = .empty
            progressTotal = 0
        } else if planSummary.hasPlan {
            progressTotal = max(progressTotal, planSummary.total)
        } else {
            progressTotal = 0
        }
        showWarningForMissingSource = !sourceExists

        // 引擎在后台跑，日志/预览/结果通过 AsyncThrowingStream 回到主线程。
        // 这样不再需要「后台线程改可变数组 + 手动 flush 回主线程」，
        // 日志顺序与 isRunning 的复位都由语言保证（D9）。
        runTask = Task { @MainActor in
            defer {
                isRunning = false
                isStopping = false
                cancellation = nil
                runTask = nil
            }
            do {
                for try await event in OrganizerEngine.stream(opts, dryRun: dryRun,
                                                              cancellation: token,
                                                              trashDeletions: deleteToTrash) {
                    switch event {
                    case .log(let line):
                        logs.append(line)
                        if !dryRun {
                            let trimmed = line.trimmingCharacters(in: .whitespaces)
                            if line.hasPrefix("  · ") || trimmed.hasPrefix("⚠ ") {
                                progressDone += 1
                                if progressTotal > 0 {
                                    progressDone = min(progressDone, progressTotal)
                                }
                            }
                        }
                    case .preview(let lines):
                        applyPreviewLines(lines)
                    case .finished(let result):
                        if !dryRun {
                            let actual = result.moved + result.renamed + result.deletedEmptyFolders
                            if result.cancelled {
                                let current = max(progressDone, actual)
                                progressDone = progressTotal > 0
                                    ? min(current, progressTotal)
                                    : current
                            } else {
                                if progressTotal == 0 {
                                    progressTotal = actual + result.skipped.count
                                }
                                progressDone = progressTotal
                            }
                        }
                        outcome = result.cancelled ? .stopped(result.summary) : .success(result.summary)
                    }
                }
                if dryRun { outcome = .success("预览完成") }
            } catch {
                logs.append("错误：\(error.localizedDescription)")
                outcome = dryRun ? .success("预览完成")
                                 : .failure("整理失败：\(error.localizedDescription)")
            }
        }
    }

    /// 「停止」：置位取消令牌，引擎在下一个文件操作前停下。
    /// 已完成的动作保留在磁盘上，未做的项目一个都不动（D10）。
    func stop() {
        guard isRunning, !isStopping else { return }
        isStopping = true
        cancellation?.cancel()
        logs.append("⏹ 已请求停止，正在收尾…")
    }
}
