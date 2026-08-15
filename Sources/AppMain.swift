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
    @Published var logs: [String] = []
    @Published var resultText = ""
    @Published var showWarningForMissingSource = false

    private let fm = FileManager.default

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

    func run(dry: Bool) {
        guard !isRunning else { return }
        guard !sourceIsEmpty else {
            resultText = "请先选择源文件夹"
            return
        }
        let opts = options()
        let dryRun = dry
        isRunning = true
        resultText = ""
        logs = []
        showWarningForMissingSource = !sourceExists

        Task.detached(priority: .userInitiated) { [weak self] in
            let engine = OrganizerEngine()
            var pending: [String] = []

            func flush() {
                guard !pending.isEmpty else { return }
                let batch = pending
                pending = []
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.logs.append(contentsOf: batch)
                }
            }

            engine.log = { line in
                pending.append(line)
                if pending.count >= 16 { flush() }
            }

            if dryRun {
                engine.log("—— 预览开始（不会改动任何文件）——")
                do {
                    let lines = try engine.plan(opts)
                    pending.append(contentsOf: lines.map { "  \($0)" })
                    pending.append("—— 预览结束，共 \(lines.count) 条操作 ——")
                } catch {
                    pending.append("错误：\(error.localizedDescription)")
                }
                flush()
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.isRunning = false
                    self.resultText = "预览完成"
                }
            } else {
                do {
                    let result = try engine.run(opts)
                    flush()
                    await MainActor.run { [weak self] in
                        guard let self else { return }
                        self.isRunning = false
                        self.resultText = result.summary
                    }
                } catch {
                    pending.append("错误：\(error.localizedDescription)")
                    flush()
                    await MainActor.run { [weak self] in
                        guard let self else { return }
                        self.isRunning = false
                        self.resultText = "整理失败：\(error.localizedDescription)"
                    }
                }
            }
        }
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
                Text("把目标文件夹中所有文件（可含文件夹）移动到目标文件夹；同名文件跳过、不覆盖。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 24)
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

                Text("规则按顺序应用到文件名。留空的规则会被跳过。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 24)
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
                Text("递归删除源文件夹下所有空文件夹。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 24)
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
            } else if !model.resultText.isEmpty {
                Image(systemName: model.resultText.hasPrefix("整理失败") || model.resultText.hasPrefix("错误") ? "exclamationmark.triangle" : "checkmark.circle")
                Text(model.resultText)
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
                model.run(dry: false)
            } label: {
                Label("开始整理", systemImage: "play.fill")
                    .frame(minWidth: 120)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.return, modifiers: [.command])
            .disabled(model.isRunning || model.sourceIsEmpty)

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