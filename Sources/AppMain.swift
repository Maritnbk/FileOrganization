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
                // 左右分栏后最小宽度需要抬到 800：再窄左栏的规则行（查找框 200 + 替换框 + Aa + 叉）
                // 会被压到「替换为」只剩一个小方块。
                .frame(minWidth: 800, minHeight: 560)
        }
        // 默认开一个能让左栏完整放下三张步骤卡、右栏装得下日志的尺寸；仍可自由缩放，最小尺寸见上。
        .defaultSize(width: 900, height: 680)
        .windowResizability(.contentMinSize)
    }
}

/// 应用级行为：关闭最后一个窗口（左上角红叉 / Cmd+W）后自动退出 App，
/// 避免残留后台进程导致 Dock 图标点击无响应。
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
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
        case .failure: return .red
        case .hint, .stopped: return .orange
        case .preparing, .nothing: return .secondary
        case .idle, .success: return .primary
        }
    }
}

// MARK: - 应用模型

@MainActor
final class AppModel: ObservableObject {
    // 目录（默认不预设，需自行选择；选择结果写入 UserDefaults，下次启动自动回显）
    @Published var sourcePath: String {
        didSet { UserDefaults.standard.set(sourcePath, forKey: "selectedSourcePath") }
    }
    @Published var useSameDestination = true
    @Published var destinationPath: String {
        didSet { UserDefaults.standard.set(destinationPath, forKey: "selectedDestinationPath") }
    }

    // 步骤开关
    @Published var moveEnabled = true
    @Published var moveFoldersToo = false
    @Published var renameEnabled = true
    @Published var renameIncludeExtensions = false
    @Published var renameUppercase = false
    @Published var deleteEmptyEnabled = true
    /// 删空夹时走废纸篓而不是直接抹掉（D10）。默认开启：误删空文件夹也能拖回来。
    @Published var deleteToTrash = true

    // 重命名规则（无预设；添加后自动保存，重启保留）
    @Published var rules: [RenameRule] {
        didSet {
            if let data = try? JSONEncoder().encode(rules) {
                UserDefaults.standard.set(data, forKey: Self.rulesKey)
            }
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

    private let fm = FileManager.default
    private var cancellation: CancellationToken?
    private var runTask: Task<Void, Never>?
    /// 正在后台算计划（大文件夹里遍历整棵树要几秒），挡住重复点击。
    private var isPreparingPlan = false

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
        outcome = .preparing("正在检查将要整理的内容…")

        Task.detached(priority: .userInitiated) {
            let engine = OrganizerEngine()
            // 注意：这里的 planResult 是 Result，不要和 AppModel.outcome（RunOutcome）混为一谈。
            let planResult: Result<OrganizePlan, Error>
            do {
                planResult = .success(try engine.makePlan(opts))
            } catch {
                planResult = .failure(error)
            }
            await MainActor.run {
                self.isPreparingPlan = false
                switch planResult {
                case .success(let plan):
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
        let token = CancellationToken()
        cancellation = token
        isRunning = true
        isStopping = false
        outcome = .idle
        logs = []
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
                    case .preview(let lines):
                        logs.append(contentsOf: lines.map { "  \($0)" })
                    case .finished(let result):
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

// MARK: - 主界面

struct ContentView: View {
    @EnvironmentObject private var model: AppModel

    // 左右分栏的比例（记忆，重启后保持）
    //
    // key 换成了 settingsPaneSplitRatio：老版本存的是上下布局的 0.68，语义完全不同，
    // 沿用同一个 key 会把「上方面板高度占比」当成「左栏宽度占比」，让左栏莫名偏窄。
    @AppStorage("settingsPaneSplitRatio") private var splitRatio: Double = 0.64
    private let leftPaneMinWidth: CGFloat = 380
    private let rightPaneMinWidth: CGFloat = 280

    var body: some View {
        VStack(spacing: 0) {
            // 左 = 步骤设置，右 = 预览与日志；按住中间的分割条左右拖动，比例自动记住
            GeometryReader { geo in
                let total = geo.size.width
                let minLeftRatio = leftPaneMinWidth / total
                let minRightRatio = rightPaneMinWidth / total
                let clampedRatio: CGFloat = total > leftPaneMinWidth + rightPaneMinWidth
                    ? min(max(splitRatio, minLeftRatio), 1 - minRightRatio)
                    : 0.64
                HStack(spacing: 0) {
                    settingsPane
                        .frame(width: clampedRatio * total)

                    VSplitter(ratio: $splitRatio,
                              totalWidth: total,
                              leftMin: leftPaneMinWidth,
                              rightMin: rightPaneMinWidth)

                    consoleCard
                        .padding(.trailing, Metric.windowPadding)
                        .padding(.vertical, 14)
                        .frame(maxWidth: .infinity)
                        .background(Palette.page)
                }
            }

            statusBar
        }
        .background(Color(nsColor: .windowBackgroundColor))
        // 执行前确认（D10）：文案来自 makePlan，与真正执行的是同一份计划。
        .confirmationDialog("确认开始整理？", isPresented: $model.showConfirm, titleVisibility: .visible) {
            Button("开始整理", role: .destructive) { model.run(dry: false) }
            Button("取消", role: .cancel) {}
        } message: {
            Text(model.confirmMessage + "\n\n" + (model.deleteToTrash
                ? "空文件夹会移到废纸篓，可以恢复；移动与改名不可撤销。"
                : "移动、改名与删除都不可撤销。"))
        }
    }

    private var settingsPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                folderCard.cardSurface()

                sectionLabel("整理流程")
                    .padding(.top, 2)

                VStack(spacing: Metric.cardSpacing) {
                    step1Card.cardSurface()
                    step2Card.cardSurface()
                    step3Card.cardSurface()
                }
            }
            // 左栏右侧留给分割条，只留 12；左边与窗口留 20 的标准内边距。
            .padding(.leading, Metric.windowPadding)
            .padding(.trailing, 12)
            .padding(.vertical, 14)
        }
        .background(Palette.page)
    }

    /// 分区标题：小号、次要色、左对齐（原来是居中的 title3，会把视线拉到中间）。
    private func sectionLabel(_ title: String) -> some View {
        Text(title)
            .font(Typography.sectionLabel)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 2)
    }

    // MARK: 文件夹卡

    /// 源 / 目标两行合成一块卡：一眼看清「从哪来到哪去」。
    private var folderCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                folderGlyph(active: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.sourceIsEmpty ? "源文件夹" : model.sourceURL.lastPathComponent)
                        .font(Typography.folderTitle)
                    TextField("尚未选择，请点「更改…」", text: $model.sourcePath)
                        .textFieldStyle(.plain)
                        .font(Typography.path)
                        .foregroundStyle(.secondary)
                        .truncationMode(.middle)
                        .help("可以直接输入或粘贴路径")
                }
                Spacer(minLength: 8)
                Button("更改…") { model.pickSource() }
                    .fixedSize()
            }
            .padding(.vertical, 6)

            if model.moveEnabled {
                Divider()

                HStack(spacing: 12) {
                    folderGlyph(active: !model.useSameDestination)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("目标文件夹")
                            .font(Typography.folderTitle)
                        if model.useSameDestination {
                            Text("与源文件夹相同")
                                .font(Typography.path)
                                .foregroundStyle(.secondary)
                        } else {
                            TextField("尚未选择，请点「更改…」", text: $model.destinationPath)
                                .textFieldStyle(.plain)
                                .font(Typography.path)
                                .foregroundStyle(.secondary)
                                .truncationMode(.middle)
                                .help("可以直接输入或粘贴路径")
                        }
                    }
                    Spacer(minLength: 8)
                    Toggle("", isOn: Binding(
                        get: { model.useSameDestination },
                        set: { model.setUseSameDestination($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .accessibilityLabel("目标文件夹与源文件夹相同")
                    .help("打开时整理结果留在源文件夹里")
                    Button("更改…") { model.pickDestination() }
                        .fixedSize()
                        .disabled(model.useSameDestination)
                }
                .padding(.vertical, 6)
            }
        }
    }

    private func folderGlyph(active: Bool) -> some View {
        Image(systemName: "folder.fill")
            .font(.system(size: 21))
            .foregroundStyle(active ? AnyShapeStyle(Color.accentColor)
                                    : AnyShapeStyle(Color.secondary.opacity(0.45)))
            .frame(width: 26)
    }

    // MARK: 步骤卡头

    /// 编号 + 名称 + 一句说明 + 开关。
    ///
    /// 名称里不再带「步骤①」——编号交给徽章；可访问性标签仍保留完整说法，
    /// 屏幕阅读器读到的和改动前一致。
    private func stepHeader(_ index: Int,
                            _ title: String,
                            accessibilityLabel: String,
                            subtitle: String,
                            isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(isOn.wrappedValue ? AnyShapeStyle(Color.accentColor)
                                            : AnyShapeStyle(Color.secondary.opacity(0.16)))
                    .frame(width: Metric.badgeSize, height: Metric.badgeSize)
                Text("\(index)")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(isOn.wrappedValue ? Color.white : Color.secondary)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Typography.stepTitle)
                    .foregroundStyle(isOn.wrappedValue ? Color.primary : Color.secondary)
                Text(subtitle)
                    .font(Typography.stepSubtitle)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel(accessibilityLabel)
        }
    }

    private func stepFootnote(_ text: String, warning: Bool = false) -> some View {
        Text(text)
            .font(.system(size: 10.5))
            .foregroundStyle(warning ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.secondary))
            .padding(.leading, Metric.stepIndent)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: 步骤 1

    private var step1Card: some View {
        VStack(alignment: .leading, spacing: Metric.cardSpacing) {
            stepHeader(1, "移动文件",
                       accessibilityLabel: "步骤① 移动文件",
                       subtitle: "含子文件夹；同名跳过、不覆盖",
                       isOn: $model.moveEnabled)

            if model.moveEnabled {
                Toggle("是否包含文件夹", isOn: $model.moveFoldersToo)
                    .font(.footnote)
                    .padding(.leading, Metric.stepIndent)

                if model.moveFoldersToo && model.useSameDestination {
                    stepFootnote("当前源与目标相同：文件夹无需移动，此开关仅在指定了不同的目标文件夹时生效。",
                                 warning: true)
                }
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: 步骤 2

    private var step2Card: some View {
        VStack(alignment: .leading, spacing: Metric.cardSpacing) {
            stepHeader(2, "重命名",
                       accessibilityLabel: "步骤② 重命名文件名",
                       subtitle: model.rules.isEmpty ? "还没有规则" : "\(model.rules.count) 条规则，按顺序应用",
                       isOn: $model.renameEnabled)

            if model.renameEnabled {
                Toggle("是否包含拓展名", isOn: $model.renameIncludeExtensions)
                    .font(.footnote)
                    .padding(.leading, Metric.stepIndent)

                Toggle("字母改为大写", isOn: $model.renameUppercase)
                    .font(.footnote)
                    .padding(.leading, Metric.stepIndent)

                if model.rules.isEmpty {
                    stepFootnote("暂无规则（无预设），点下方「添加规则」新增。")
                }

                ForEach(Array(model.rules.enumerated()), id: \.element.id) { index, rule in
                    ruleRow(rule: rule, index: index)
                }

                Button {
                    model.rules.append(RenameRule(find: "", replaceWith: ""))
                } label: {
                    Label("添加规则", systemImage: "plus.circle")
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .font(.system(size: 11))
                .padding(.leading, Metric.stepIndent)

                stepFootnote("规则从上到下依次应用，每条的输出是下一条的输入（不是并列的替换表）。留空的规则会被跳过。")
            }
        }
        .padding(.vertical, 2)
    }

    /// 一条规则：查找 → 替换 → 「Aa」忽略大小写 → 删除。
    ///
    /// 「Aa」是真开关（`.toggleStyle(.button)`），开着小写边界才不敏感——
    /// 原来的写法是开关 + 单独一行「忽略大小写」文字，两处信息说同一件事。
    private func ruleRow(rule: RenameRule, index: Int) -> some View {
        HStack(spacing: 8) {
            TextField("查找", text: Binding(
                get: { rule.find },
                set: { model.rules[index].find = $0 }
            ))
            .textFieldStyle(.roundedBorder)
            .frame(width: Metric.findColumn)

            Image(systemName: "arrow.right")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)

            TextField("替换为", text: Binding(
                get: { rule.replaceWith },
                set: { model.rules[index].replaceWith = $0 }
            ))
            .textFieldStyle(.roundedBorder)
            .frame(maxWidth: .infinity)

            Button {
                model.rules[index].ignoreCase.toggle()
            } label: {
                Text("Aa")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(rule.ignoreCase ? AnyShapeStyle(Color.white)
                                                     : AnyShapeStyle(Color.secondary))
                    .frame(width: 24, height: 17)
                    .background(
                        Capsule().fill(rule.ignoreCase ? AnyShapeStyle(Color.accentColor)
                                                       : AnyShapeStyle(Color.secondary.opacity(0.12)))
                    )
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(rule.ignoreCase ? "忽略大小写（已开启，点击关闭）" : "区分大小写（点击忽略大小写）")
            .accessibilityLabel("忽略大小写")
            .accessibilityValue(rule.ignoreCase ? "开启" : "关闭")

            Button(role: .destructive) {
                model.rules.remove(at: index)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color.secondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("删除该规则")
            .accessibilityLabel("删除该规则")
        }
        .padding(.leading, Metric.stepIndent)
    }

    // MARK: 步骤 3

    private var step3Card: some View {
        VStack(alignment: .leading, spacing: Metric.cardSpacing) {
            stepHeader(3, "清理空文件夹",
                       accessibilityLabel: "步骤③ 删除空文件夹",
                       subtitle: model.deleteToTrash ? "空文件夹移到废纸篓，可恢复" : "空文件夹直接删除，不可恢复",
                       isOn: $model.deleteEmptyEnabled)

            if model.deleteEmptyEnabled {
                Toggle("删除时移到废纸篓（可恢复）", isOn: $model.deleteToTrash)
                    .font(.footnote)
                    .padding(.leading, Metric.stepIndent)

                // 只在「真的不可恢复」时才占用一行警告；正常情况由副标题说明就够。
                if !model.deleteToTrash {
                    stepFootnote("已关闭废纸篓：空文件夹会被直接删除，删除后不可恢复。", warning: true)
                }
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: 底部状态栏

    /// 结果横幅 + 分隔线 + 按钮栏三行合并成一行：左边说状态，右边是动作。
    private var statusBar: some View {
        HStack(spacing: 12) {
            statusView
                .frame(maxWidth: .infinity, alignment: .leading)

            // 运行中只留「停止」：既避免两个高亮按钮抢视线，也避免误点再次启动。
            if model.isRunning {
                Button(role: .destructive) {
                    model.stop()
                } label: {
                    Label(model.isStopping ? "正在停止…" : "停止", systemImage: "stop.fill")
                        .frame(minWidth: 92)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(model.isStopping)
            } else {
                Button {
                    model.run(dry: true)
                } label: {
                    Label("预览（干跑）", systemImage: "eye")
                }
                .disabled(model.sourceIsEmpty)

                Button {
                    model.requestRun()
                } label: {
                    Label("开始整理", systemImage: "play.fill")
                        .frame(minWidth: 92)
                }
                .buttonStyle(.borderedProminent)
                // 原来是 ⌘↩，紧挨 ⌘W/⌘Q 且一键就动文件，误触代价太高（D10）。
                .keyboardShortcut(.return, modifiers: [.command, .shift])
                .disabled(model.sourceIsEmpty)
            }
        }
        .padding(.horizontal, Metric.windowPadding)
        .frame(height: Metric.barHeight)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .top) { Divider() }
    }

    /// 状态文案按「标题：细节」分成两行——标题加粗，细节次要色。
    /// 文案本身一个字不改，只是把已有的冒号当分隔符排版。
    private var outcomeLines: (head: String, detail: String?) {
        let text = model.outcome.text
        guard let colon = text.firstIndex(of: "：") else { return (text, nil) }
        let head = String(text[..<colon])
        let detail = String(text[text.index(after: colon)...])
        return (head, detail.isEmpty ? nil : detail)
    }

    @ViewBuilder
    private var statusView: some View {
        if model.isRunning {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.isStopping ? "正在停止…" : "正在整理…")
                        .font(Typography.statusTitle)
                    Text(model.isStopping ? "会在当前这一步结束后停下" : "正在按顺序处理，随时可以停止")
                        .font(Typography.statusDetail)
                        .foregroundStyle(.tertiary)
                }
            }
        } else if model.outcome != .idle {
            HStack(spacing: 8) {
                Image(systemName: model.outcome.icon)
                    .font(.system(size: 13))
                    .foregroundStyle(model.outcome.tint)
                VStack(alignment: .leading, spacing: 1) {
                    Text(outcomeLines.head)
                        .font(Typography.statusTitle)
                        .foregroundStyle(model.outcome.tint)
                    if let detail = outcomeLines.detail {
                        Text(detail)
                            .font(Typography.statusDetail)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        } else if model.sourceIsEmpty {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 13))
                    .foregroundStyle(.orange)
                Text("请先选择源文件夹")
                    .font(Typography.statusTitle)
                    .foregroundStyle(.orange)
            }
        } else if !model.sourceExists {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 13))
                    .foregroundStyle(.orange)
                Text("源文件夹不存在（可能路径错误或卷未挂载）")
                    .font(Typography.statusTitle)
                    .foregroundStyle(.orange)
            }
        } else {
            Text("就绪")
                .font(Typography.statusTitle)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: 日志控制台

    /// 日志区外面加一层壳：标题 + 条数 + 清空，空状态给一句引导。
    private var consoleCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("预览与日志")
                    .font(Typography.consoleTitle)
                    .foregroundStyle(.secondary)
                if !model.logs.isEmpty {
                    Text("\(model.logs.count)")
                        .font(Typography.consoleMeta)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                Button("清空") {
                    model.logs = []
                }
                .buttonStyle(.plain)
                .font(Typography.consoleMeta)
                .foregroundStyle(canClearLogs ? AnyShapeStyle(Color.accentColor)
                                              : AnyShapeStyle(Color.secondary.opacity(0.6)))
                .disabled(!canClearLogs)
                .accessibilityLabel("清空日志")
            }
            .padding(.horizontal, Metric.cardPadding)
            .padding(.vertical, 9)

            Divider()

            if model.logs.isEmpty {
                consoleEmptyState
            } else {
                logArea
            }
        }
        .frame(maxHeight: .infinity)
        .background(Palette.card)
        .clipShape(RoundedRectangle(cornerRadius: Metric.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Metric.cardRadius, style: .continuous)
            .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.5))
    }

    private var canClearLogs: Bool {
        !model.isRunning && !model.logs.isEmpty
    }

    private var consoleEmptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "list.bullet.rectangle")
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(.quaternary)
                .padding(.bottom, 2)
            Text("还没有运行过")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            Text("点「预览」可以先看一眼，不会动你的文件")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 20)
    }

    private var logArea: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(model.logs.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(Typography.consoleLine)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(8)
            }
            .onChange(of: model.logs.count) {
                if let last = model.logs.indices.last {
                    proxy.scrollTo(last, anchor: .bottom)
                }
            }
        }
        .frame(minHeight: Metric.consoleMinHeight)
    }
}

/// 卡片外观：白底 + 发丝描边。
///
/// 原来靠 `Form(.grouped)` 自动给每段套一层卡片，但 Form 会统一改写内边距、
/// 把多个 Section 强行拆成一堆同构卡片；这里自己画一层，步骤卡片的内部排布才完全可控。
private struct CardSurface: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, Metric.cardPadding)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Metric.cardRadius, style: .continuous)
                    .fill(Palette.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Metric.cardRadius, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
            )
    }
}

extension View {
    func cardSurface() -> some View { modifier(CardSurface()) }
}

/// 可拖拽的左右分割条：按住拖动调整左栏（设置）与右栏（预览与日志）的宽度占比，
/// 比例通过 Binding 实时写回（由 @AppStorage 持久化）。
///
/// 和原来的上下分割条是同一个交互，只换了轴：胶囊从横的变成竖的、光标从 resizeUpDown
/// 换成 resizeLeftRight、比例算的是宽度而不是高度。
private struct VSplitter: View {
    @Binding var ratio: Double
    let totalWidth: CGFloat
    let leftMin: CGFloat
    let rightMin: CGFloat

    @State private var dragStartRatio: Double = 0
    @State private var isDragging = false
    @State private var isHovering = false

    var body: some View {
        ZStack {
            Color.clear
            Capsule()
                .fill(isDragging ? Color.accentColor.opacity(0.85)
                                 : Color.secondary.opacity(isHovering ? 0.55 : 0.22))
                .frame(width: 3, height: 40)
        }
        .frame(width: 5)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle().inset(by: -6))
        .onHover { hovering in
            isHovering = hovering
            hovering ? NSCursor.resizeLeftRight.push() : NSCursor.pop()
        }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if !isDragging {
                        isDragging = true
                        dragStartRatio = ratio
                    }
                    let minRatio = Double(leftMin) / Double(totalWidth)
                    let maxRatio = 1 - Double(rightMin) / Double(totalWidth)
                    let newRatio = (dragStartRatio * Double(totalWidth)
                                    + Double(value.startLocation.x)
                                    + Double(value.translation.width)) / Double(totalWidth)
                    ratio = min(max(newRatio, minRatio), maxRatio)
                }
                .onEnded { _ in
                    isDragging = false
                }
        )
        .help("拖动调整设置区与日志区的宽度（自动记住）")
    }
}