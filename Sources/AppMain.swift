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
                .frame(minWidth: 680, minHeight: 620)
        }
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

    // 分割比例（记忆，重启后保持）
    @AppStorage("settingsLogSplitRatio") private var splitRatio: Double = 0.62
    private let topPaneMinHeight: CGFloat = 240
    private let logPaneMinHeight: CGFloat = 100
    private let pathFieldWidth: CGFloat = 360   // 源/目标文件夹路径框统一宽度

    var body: some View {
        VStack(spacing: 0) {
            // 可拖拽分割条：上方=步骤设置，下方=日志/预览；按住分隔处拖动分配占比，比例自动记住
            GeometryReader { geo in
                let total = geo.size.height
                let minTopRatio = topPaneMinHeight / total
                let minBottomRatio = logPaneMinHeight / total
                let clampedRatio: CGFloat = total > topPaneMinHeight + logPaneMinHeight
                    ? min(max(splitRatio, minTopRatio), 1 - minBottomRatio)
                    : 0.5
                VStack(spacing: 0) {
                    settingsPane
                        .frame(height: clampedRatio * total)

                    DraggableDivider(ratio: $splitRatio,
                                     totalHeight: total,
                                     topMin: topPaneMinHeight,
                                     bottomMin: logPaneMinHeight)

                    logArea
                        .frame(maxHeight: .infinity)
                }
            }

            Divider()

            resultBanner
                .padding(.horizontal, 16)
                .padding(.top, 6)

            buttonsBar
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
        }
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
            Form {
                Section {
                    folderRow(title: "源文件夹", path: $model.sourcePath, action: model.pickSource)
                    if model.moveEnabled {
                        destinationSection
                    }
                } header: {
                    sectionHeader("文件夹设置")
                }

                Section {
                    step1Section
                    step2Section
                    step3Section
                } header: {
                    sectionHeader("整理步骤")
                }
            }
            .formStyle(.grouped)
        }
    }

    /// 分区标题：放大字号并居中显示
    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.title3.weight(.semibold))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 2)
    }

    // MARK: 行组件

    /// 移动目标文件夹：默认与源文件夹相同；取消勾选后可自由选择其它文件夹。
    private var destinationSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(
                get: { model.useSameDestination },
                set: { model.setUseSameDestination($0) }
            )) {
                Text("移动目标文件夹：与源文件夹相同")
            }

            if !model.useSameDestination {
                // 与「源文件夹」行结构一致：标签 + Spacer + 等宽输入框 + 按钮，保证左右对齐
                HStack(spacing: 8) {
                    Text("目标文件夹")
                        .frame(width: 84, alignment: .leading)
                    Spacer(minLength: 8)
                    TextField(model.destinationPath.isEmpty ? "尚未选择，请点「选择…」" : "", text: $model.destinationPath)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: pathFieldWidth)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("选择…") { model.pickDestination() }
                        .fixedSize()
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 2)

                Text("文件将移动到所选文件夹；遇到同名文件会跳过、不覆盖。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 24)
            }
        }
        .padding(.vertical, 2)
    }

    private func folderRow(title: String, path: Binding<String>, action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .frame(width: 84, alignment: .leading)
            Spacer(minLength: 8)
            TextField(path.wrappedValue.isEmpty ? "尚未选择，请点「选择…」" : "", text: path)
                .textFieldStyle(.roundedBorder)
                .frame(width: pathFieldWidth)
                .fixedSize(horizontal: false, vertical: true)
            Button("选择…", action: action)
                .fixedSize()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: 步骤 1

    private var step1Section: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $model.moveEnabled) {
                Label("步骤① 移动文件", systemImage: "folder")
            }
            .toggleStyle(.switch)

            if model.moveEnabled {
                Toggle("是否包含文件夹", isOn: $model.moveFoldersToo)
                    .font(.footnote)
                    .padding(.leading, 24)
                Text("把源文件夹中的文件（含子文件夹里的）移动到目标文件夹；同名文件跳过、不覆盖。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 24)
                    .fixedSize(horizontal: false, vertical: true)
                if model.moveFoldersToo && model.useSameDestination {
                    Text("当前源与目标相同：文件夹无需移动，此开关仅在指定了不同的目标文件夹时生效。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .padding(.leading, 24)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: 步骤 2

    private var step2Section: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $model.renameEnabled) {
                Label("步骤② 重命名文件名", systemImage: "text.badge.minus")
            }
            .toggleStyle(.switch)

            if model.renameEnabled {
                Toggle("是否包含拓展名", isOn: $model.renameIncludeExtensions)
                    .font(.footnote)
                    .padding(.leading, 24)

                Toggle(isOn: $model.renameUppercase) {
                    Label("字母改为大写", systemImage: "textformat.alt")
                }
                .font(.footnote)
                .padding(.leading, 24)

                if model.rules.isEmpty {
                    Text("暂无规则（无预设），点下方「添加规则」新增。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 24)
                }

                ForEach(Array(model.rules.enumerated()), id: \.element.id) { index, rule in
                    ruleRow(rule: rule, index: index)
                }

                Button {
                    model.rules.append(RenameRule(find: "", replaceWith: ""))
                } label: {
                    Label("添加规则", systemImage: "plus.circle")
                }
                .padding(.leading, 24)

                Text("规则从上到下依次应用，每条的输出是下一条的输入（不是并列的替换表）。留空的规则会被跳过。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 24)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
    }

    private func ruleRow(rule: RenameRule, index: Int) -> some View {
        HStack(spacing: 8) {
            TextField("查找", text: Binding(
                get: { rule.find },
                set: { model.rules[index].find = $0 }
            ))
            .textFieldStyle(.roundedBorder)

            Text("→").foregroundStyle(.secondary)

            TextField("替换为", text: Binding(
                get: { rule.replaceWith },
                set: { model.rules[index].replaceWith = $0 }
            ))
            .textFieldStyle(.roundedBorder)

            Toggle("", isOn: Binding(
                get: { rule.ignoreCase },
                set: { model.rules[index].ignoreCase = $0 }
            ))
            .labelsHidden()
            .help("忽略大小写")

            Text("忽略大小写")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 84, alignment: .leading)

            Button(role: .destructive) {
                model.rules.remove(at: index)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("删除该规则")
        }
        .padding(.leading, 24)
    }

    // MARK: 步骤 3

    private var step3Section: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $model.deleteEmptyEnabled) {
                Label("步骤③ 删除空文件夹", systemImage: "folder.badge.minus")
            }
            .toggleStyle(.switch)

            if model.deleteEmptyEnabled {
                Toggle("删除时移到废纸篓（可恢复）", isOn: $model.deleteToTrash)
                    .font(.footnote)
                    .padding(.leading, 24)

                Text(model.deleteToTrash
                     ? "递归删除源文件夹下所有空文件夹；删除时移到废纸篓，删错了可以从废纸篓拖回来。"
                     : "递归删除源文件夹下所有空文件夹；已关闭废纸篓，删除后不可恢复。")
                    .font(.caption)
                    .foregroundStyle(model.deleteToTrash ? Color.secondary : Color.orange)
                    .padding(.leading, 24)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: 结果与按钮

    private var resultBanner: some View {
        HStack(spacing: 8) {
            if model.isRunning {
                ProgressView()
                    .controlSize(.small)
                Text("正在整理…")
                    .foregroundStyle(.secondary)
            } else if model.outcome != .idle {
                Image(systemName: model.outcome.icon)
                    .foregroundStyle(model.outcome.tint)
                Text(model.outcome.text)
            } else if model.sourceIsEmpty {
                Image(systemName: "exclamationmark.triangle")
                Text("请先选择源文件夹")
                    .foregroundStyle(.orange)
            } else if !model.sourceExists {
                Image(systemName: "exclamationmark.triangle")
                Text("源文件夹不存在（可能路径错误或卷未挂载）")
                    .foregroundStyle(.orange)
            } else {
                Text("就绪")
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .font(.callout)
    }

    private var buttonsBar: some View {
        HStack {
            Button {
                model.run(dry: true)
            } label: {
                Label("预览（干跑）", systemImage: "eye")
            }
            .disabled(model.isRunning || model.sourceIsEmpty)

            Button {
                model.requestRun()
            } label: {
                Label("开始整理", systemImage: "play.fill")
                    .frame(minWidth: 120)
            }
            .buttonStyle(.borderedProminent)
            // 原来是 ⌘↩，紧挨 ⌘W/⌘Q 且一键就动文件，误触代价太高（D10）。
            .keyboardShortcut(.return, modifiers: [.command, .shift])
            .disabled(model.isRunning || model.sourceIsEmpty)

            if model.isRunning {
                Button(role: .destructive) {
                    model.stop()
                } label: {
                    Label(model.isStopping ? "正在停止…" : "停止", systemImage: "stop.fill")
                }
                .disabled(model.isStopping)
            }

            Spacer()

            Button("清空日志") {
                model.logs = []
            }
            .disabled(model.isRunning || model.logs.isEmpty)
        }
    }

    // MARK: 日志

    private var logArea: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(model.logs.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if model.logs.isEmpty {
                        Text("日志区：执行「预览」或「开始整理」后，这里会显示每步进展。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(8)
                    }
                }
                .padding(8)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .onChange(of: model.logs.count) {
                if let last = model.logs.indices.last {
                    proxy.scrollTo(last, anchor: .bottom)
                }
            }
        }
        .frame(minHeight: 100)
    }
}

/// 可拖拽分割条：按住拖动调整上下窗格占比，比例通过 Binding 实时写回（由 @AppStorage 持久化）。
private struct DraggableDivider: View {
    @Binding var ratio: Double
    let totalHeight: CGFloat
    let topMin: CGFloat
    let bottomMin: CGFloat

    @State private var dragStartRatio: Double = 0
    @State private var isDragging = false

    var body: some View {
        Rectangle()
            .fill(isDragging ? Color.accentColor.opacity(0.55) : Color(nsColor: .separatorColor))
            .frame(height: 7)
            .overlay(alignment: .center) {
                Capsule()
                    .fill(Color.secondary.opacity(0.6))
                    .frame(width: 44, height: 3)
            }
            .contentShape(Rectangle().inset(by: -6))
            .onHover { hovering in
                hovering ? NSCursor.resizeUpDown.push() : NSCursor.pop()
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !isDragging {
                            isDragging = true
                            dragStartRatio = ratio
                        }
                        let minRatio = Double(topMin) / Double(totalHeight)
                        let maxRatio = 1 - Double(bottomMin) / Double(totalHeight)
                        let newRatio = (dragStartRatio * Double(totalHeight)
                                        + Double(value.startLocation.y)
                                        + Double(value.translation.height)) / Double(totalHeight)
                        ratio = min(max(newRatio, minRatio), maxRatio)
                    }
                    .onEnded { _ in
                        isDragging = false
                    }
            )
            .help("拖动调整设置区与日志区比例（自动记住）")
    }
}