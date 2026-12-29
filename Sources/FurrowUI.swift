import SwiftUI
import AppKit

// MARK: - Furrow · 工作底稿（原生 macOS 界面）

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage("furrowPaneSplitRatio") private var splitRatio: Double = 0.44
    @AppStorage("furrowLogHeight") private var logHeight: Double = Double(Metric.logDefaultHeight)

    var body: some View {
        ZStack {
            Palette.paper.ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                workspace
            }
        }
        .preferredColorScheme(.light)
        .background(
            WindowAccessor { window in
                window.backgroundColor = Palette.paperNS
                window.titlebarAppearsTransparent = true
                window.titleVisibility = .hidden
                window.titlebarSeparatorStyle = .none
                window.isOpaque = true
            }
            .allowsHitTesting(false)
        )
        .confirmationDialog("确认开始整理？", isPresented: $model.showConfirm, titleVisibility: .visible) {
            Button("开始整理", role: .destructive) { model.run(dry: false) }
            Button("再看看", role: .cancel) {}
        } message: {
            Text(model.confirmMessage + "\n\n重名或非法项目会自动跳过、不覆盖；删除空文件夹默认移到废纸篓（可恢复）。")
        }
    }

    // MARK: - 顶栏

    private var topBar: some View {
        HStack(alignment: .center, spacing: 12) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Palette.accent)
                .frame(width: 34, height: 34)
                .overlay(
                    Text("F")
                        .font(Typography.display(20, .semibold))
                        .foregroundStyle(Palette.accentInk)
                )
                .shadow(color: Palette.accent.opacity(0.22), radius: 8, x: 0, y: 4)

            Text("文件整理")
                .font(Typography.brandTitle)
                .foregroundStyle(Palette.ink)
                .tracking(-0.6)

            Spacer(minLength: 16)

            HStack(alignment: .center, spacing: 9) {
                Circle()
                    .fill(topStatusColor)
                    .frame(width: 7, height: 7)
                    .shadow(color: topStatusColor.opacity(0.35), radius: 3, x: 0, y: 0)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(topStatusTitle)
                        .font(Typography.statusTitle)
                        .foregroundStyle(topStatusColor)
                    Text(topStatusDetail)
                        .font(Typography.statusDetail)
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
        .padding(.horizontal, Metric.windowPadding)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private var topStatusTitle: String {
        if model.isPreparingPlan { return "正在检查目录" }
        if model.isRunning { return model.isStopping ? "正在停止" : (model.lastRunWasDry ? "正在生成预览" : "正在整理") }
        switch model.outcome {
        case .success: return model.lastRunWasDry ? "预览已生成" : "整理完成"
        case .stopped: return "已停止"
        case .failure: return "需要处理"
        case .nothing: return "没有可执行项"
        case .hint: return "需要先选择来源"
        case .preparing: return "正在检查目录"
        case .idle:
            if model.planSummary.hasPlan { return "预览已生成" }
            return model.sourceIsEmpty ? "等待选择来源" : "等待预览"
        }
    }

    private var topStatusDetail: String {
        if model.isPreparingPlan { return "正在后台生成计划…" }
        if model.isRunning {
            return model.progressTotal > 0
                ? "已处理 \(model.progressDone) / \(model.progressTotal) 项"
                : "正在本机处理…"
        }
        switch model.outcome {
        case .success(let text):
            if model.lastRunWasDry {
                return model.planSummary.hasPlan
                    ? "共 \(model.planSummary.total) 项操作 · 尚未改动任何文件"
                    : text
            }
            return "共 \(model.planSummary.total) 项操作 · 已在本机完成"
        case .stopped:
            return "共 \(model.planSummary.total) 项操作 · 已完成 \(model.progressDone) 项"
        case .failure(let text), .hint(let text), .nothing(let text), .preparing(let text):
            return text
        case .idle:
            if model.planSummary.hasPlan {
                return "共 \(model.planSummary.total) 项操作 · 尚未改动任何文件"
            }
            return model.sourceIsEmpty
                ? "先选择来源目录，再生成预览"
                : "来源已就绪，点「预览方案」生成计划"
        }
    }

    private var topStatusColor: Color {
        if model.isPreparingPlan || model.isRunning { return Palette.accent }
        switch model.outcome {
        case .success: return Palette.green
        case .stopped: return Palette.warning
        case .failure: return Palette.danger
        case .nothing, .hint: return Palette.warning
        case .preparing: return Palette.accent
        case .idle: return model.planSummary.hasPlan ? Palette.green : Palette.muted
        }
    }

    // MARK: - 工作区

    private var workspace: some View {
        GeometryReader { geo in
            let leftWidth = clampedLeftWidth(total: geo.size.width)
            HStack(alignment: .top, spacing: 0) {
                settingsColumn
                    .frame(width: leftWidth)
                FurrowSplitter(
                    ratio: $splitRatio,
                    totalWidth: geo.size.width,
                    leftMin: Metric.leftPaneMinWidth,
                    rightMin: Metric.rightPaneMinWidth,
                    gap: Metric.splitterWidth
                )
                .frame(width: Metric.splitterWidth)
                sheet
                    .frame(width: max(0, geo.size.width - Metric.windowPadding * 2 - Metric.splitterWidth - leftWidth))
            }
            .padding(.horizontal, Metric.windowPadding)
            .padding(.top, 12)
            .padding(.bottom, Metric.windowPadding)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func clampedLeftWidth(total: CGFloat) -> CGFloat {
        let available = max(0, total - Metric.windowPadding * 2 - Metric.splitterWidth)
        let desired = CGFloat(splitRatio) * available
        let maxLeft = max(Metric.leftPaneMinWidth, available - Metric.rightPaneMinWidth)
        return min(max(desired, Metric.leftPaneMinWidth), maxLeft)
    }

    // MARK: - 左栏：整理设置

    private var settingsColumn: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text("整理设置")
                        .font(Typography.panelTitle)
                        .foregroundStyle(Palette.ink)
                        .tracking(-0.4)
                    Spacer()
                    Text("form / 01")
                        .font(Typography.panelNote)
                        .foregroundStyle(Palette.muted)
                        .tracking(0.5)
                }
                .padding(.bottom, 12)

                folderSection
                stepsHeader
                stepsSection
                controlsNote
            }
            .padding(Metric.panelPadding)
        }
        .background(Palette.paper2)
        .clipShape(RoundedRectangle(cornerRadius: Metric.panelRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Metric.panelRadius, style: .continuous)
                .stroke(Palette.rule, lineWidth: 1)
        )
        .shadow(color: Palette.ink.opacity(0.07), radius: 14, x: 0, y: 8)
    }

    private var folderSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 来源目录
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text("来源目录")
                        .font(Typography.fieldLabel)
                        .foregroundStyle(Palette.muted)
                        .tracking(0.4)
                    Spacer()
                    Button("浏览") { model.pickSource() }
                        .buttonStyle(.plain)
                        .font(Typography.link)
                        .foregroundStyle(Palette.green)
                        .underline()
                        .disabled(model.isBusy)
                        .opacity(model.isBusy ? 0.4 : 1)
                }
                FurrowPathField(placeholder: "选择或输入来源路径…", text: $model.sourcePath)
                    .disabled(model.isBusy)
                if model.showWarningForMissingSource {
                    Text("这个路径不存在，请重新选择。")
                        .font(Typography.footnote)
                        .foregroundStyle(Palette.danger)
                }
            }
            .padding(.bottom, 10)
            .overlay(alignment: .bottom) { DashedHairline().frame(height: 1) }

            // 目标目录
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text("目标目录")
                        .font(Typography.fieldLabel)
                        .foregroundStyle(Palette.muted)
                        .tracking(0.4)
                    Spacer()
                    if !model.useSameDestination {
                        Button("浏览") { model.pickDestination() }
                            .buttonStyle(.plain)
                            .font(Typography.link)
                            .foregroundStyle(Palette.green)
                            .underline()
                            .disabled(model.isBusy)
                            .opacity(model.isBusy ? 0.4 : 1)
                    }
                }
                if model.useSameDestination {
                    Text("与源文件夹相同")
                        .font(Typography.fieldValue)
                        .foregroundStyle(Palette.muted)
                        .padding(.vertical, 5)
                } else {
                    FurrowPathField(placeholder: "选择或输入目标路径…", text: $model.destinationPath)
                        .disabled(model.isBusy)
                }
            }
            .padding(.top, 10)
            .padding(.bottom, 10)
            .overlay(alignment: .bottom) { DashedHairline().frame(height: 1) }

            // 自定义目标开关
            HStack(alignment: .top, spacing: 10) {
                FurrowSwitch(
                    isOn: Binding(
                        get: { !model.useSameDestination },
                        set: { model.setUseSameDestination(!$0) }
                    ),
                    accessibilityLabel: "整理到另一个目录"
                )
                .disabled(model.isBusy)
                .padding(.top, 2)

                VStack(alignment: .leading, spacing: 2) {
                    Text("整理到另一个目录")
                        .font(Typography.stepTitle)
                        .foregroundStyle(Palette.ink)
                    Text("关闭后，文件收拢、重命名与清理都在原目录完成")
                        .font(Typography.stepSubtitle)
                        .foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 10)
        }
    }

    private var stepsHeader: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("操作步骤")
                .font(Typography.sectionLabel)
                .foregroundStyle(Palette.muted)
                .tracking(0.6)
            Spacer()
            Text("03 steps")
                .font(Typography.sectionCount)
                .foregroundStyle(Palette.muted)
                .tracking(0.4)
        }
        .padding(.top, 14)
        .padding(.bottom, 5)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.ink.opacity(0.72)).frame(height: 1)
        }
    }

    private var stepsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            stepCard(
                index: 1,
                title: "移动文件",
                subtitle: "把子文件夹里的文件收拢到目标目录。",
                isOn: $model.moveEnabled
            ) {
                VStack(alignment: .leading, spacing: 7) {
                    FurrowCheckBox(title: "同时移动文件夹", isOn: $model.moveFoldersToo)
                    if model.useSameDestination {
                        Text("目标与来源相同；文件夹无需移动，此选项仅对自定义目标生效。")
                            .font(Typography.footnote)
                            .foregroundStyle(Palette.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            Rectangle().fill(Palette.rule.opacity(0.8)).frame(height: 1)

            stepCard(
                index: 2,
                title: "重命名",
                subtitle: "用查找替换规则让文件名重新可读。",
                isOn: $model.renameEnabled
            ) {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("查找与替换")
                            .font(Typography.sectionLabel)
                            .foregroundStyle(Palette.muted)
                            .tracking(0.4)
                        Spacer()
                        Button("添加一条") { addRule() }
                            .buttonStyle(.plain)
                            .font(Typography.link)
                            .foregroundStyle(Palette.green)
                            .underline()
                    }

                    if model.rules.isEmpty {
                        Text("还没有规则。添加一条后，可以把 IMG_ 换成「照片_」这样的可读名称。")
                            .font(Typography.footnote)
                            .foregroundStyle(Palette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        VStack(spacing: 6) {
                            ForEach($model.rules) { $rule in
                                RuleRow(rule: $rule, onDelete: {
                                    model.rules.removeAll { $0.id == rule.id }
                                })
                            }
                        }
                    }

                    HStack(spacing: 14) {
                        FurrowCheckBox(title: "包含扩展名", isOn: $model.renameIncludeExtensions)
                        FurrowCheckBox(title: "转为大写", isOn: $model.renameUppercase)
                    }

                    Text("规则按从上到下的顺序依次应用；重名或非法名称会自动跳过。")
                        .font(Typography.footnote)
                        .foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Rectangle().fill(Palette.rule.opacity(0.8)).frame(height: 1)

            stepCard(
                index: 3,
                title: "清理",
                subtitle: "删除整理后留下的空文件夹。",
                isOn: $model.deleteEmptyEnabled
            ) {
                VStack(alignment: .leading, spacing: 7) {
                    FurrowCheckBox(title: "移到废纸篓", isOn: $model.deleteToTrash)
                    if model.deleteToTrash {
                        Text("删掉的空文件夹还能从废纸篓拖回来。")
                            .font(Typography.footnote)
                            .foregroundStyle(Palette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("关闭后，空文件夹会被直接删除，无法从废纸篓恢复。")
                            .font(Typography.footnote)
                            .foregroundStyle(Palette.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func stepCard<Content: View>(
        index: Int,
        title: String,
        subtitle: String,
        isOn: Binding<Bool>,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                Text(String(format: "%02d", index))
                    .font(Typography.stepIndex)
                    .foregroundStyle(Palette.accentInk)
                    .frame(width: Metric.stepNumberSize, height: Metric.stepNumberSize)
                    .background(Circle().fill(Palette.accentSoft))

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(Typography.stepTitle)
                        .foregroundStyle(Palette.ink)
                    Text(subtitle)
                        .font(Typography.stepSubtitle)
                        .foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                FurrowSwitch(isOn: isOn, accessibilityLabel: title)
                    .disabled(model.isBusy)
            }
            .padding(.vertical, 10)

            if isOn.wrappedValue {
                content()
                    .padding(.leading, Metric.stepNumberSize + 10)
                    .padding(.bottom, 11)
            }
        }
        .animation(.easeInOut(duration: 0.16), value: isOn.wrappedValue)
    }

    private var controlsNote: some View {
        VStack(alignment: .leading, spacing: 0) {
            DashedHairline()
                .frame(height: 1)
                .padding(.top, 14)
                .padding(.bottom, 10)
            Text("先预览，再执行。重名项目自动跳过、不覆盖；所有操作仅针对当前选择的目录。")
                .font(Typography.footnote)
                .foregroundStyle(Palette.muted)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func addRule() {
        let rule = RenameRule(find: "", replaceWith: "", ignoreCase: true)
        model.rules.append(rule)
    }

    // MARK: - 右栏：计划纸面

    private var sheet: some View {
        GeometryReader { geo in
            let maxLogHeight = max(
                Metric.logMinHeight,
                min(Metric.logMaxHeight, geo.size.height - 450)
            )
            let clampedLogHeight = min(max(CGFloat(logHeight), Metric.logMinHeight), maxLogHeight)

            VStack(spacing: 0) {
                Rectangle()
                    .fill(Palette.accent)
                    .frame(height: Metric.sheetTopRuleHeight)

                sheetHeader
                statsStrip
                planListHeader
                planList
                actionRow
                progressSection
                resultBanner
                FurrowLogSplitter(
                    height: $logHeight,
                    minHeight: Metric.logMinHeight,
                    maxHeight: maxLogHeight
                )
                logSection
                    .frame(height: clampedLogHeight)
            }
            .background(Palette.sheet)
            .clipShape(RoundedRectangle(cornerRadius: Metric.sheetRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Metric.sheetRadius, style: .continuous)
                    .stroke(Palette.rule, lineWidth: 1)
            )
            .shadow(color: Palette.ink.opacity(0.08), radius: 18, x: 0, y: 10)
        }
    }

    private var sheetHeader: some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(sheetTitle)
                    .font(Typography.sheetTitle)
                    .foregroundStyle(Palette.ink)
                    .tracking(-1.0)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(sheetSubtitle)
                    .font(Typography.sheetSubtitle)
                    .foregroundStyle(Palette.muted)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            HStack(alignment: .lastTextBaseline, spacing: 6) {
                Text("\(model.planSummary.total)")
                    .font(Typography.badgeNumber)
                    .foregroundStyle(Palette.accentInk)
                    .monospacedDigit()
                Text("条动作")
                    .font(Typography.badgeUnit)
                    .foregroundStyle(Palette.accentInk)
                    .padding(.bottom, 4)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Palette.accent)
            )
        }
        .padding(.horizontal, Metric.sheetPadding)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }

    private var sheetTitle: String {
        if model.isPreparingPlan { return "正在检查" }
        if model.isRunning { return model.lastRunWasDry ? "正在预览" : "正在整理" }
        switch model.outcome {
        case .success: return model.lastRunWasDry ? "待执行" : "整理完成"
        case .stopped: return "已停止"
        case .failure: return "整理未完成"
        case .nothing: return "没有可整理项"
        case .hint, .preparing, .idle:
            return model.planSummary.hasPlan ? "待执行" : "待整理"
        }
    }

    private var sheetSubtitle: String {
        if model.isPreparingPlan { return "正在后台把每个动作写清楚…" }
        if model.isRunning {
            return model.lastRunWasDry
                ? "正在生成一份不会改动文件的预览。"
                : "正在按确认过的计划处理，可随时停止。"
        }
        switch model.outcome {
        case .success(let text):
            if model.lastRunWasDry { return "先把每个动作写清楚，再开始整理。" }
            return text
        case .stopped(let text), .failure(let text), .nothing(let text),
             .hint(let text), .preparing(let text):
            return text
        case .idle:
            return "先把每个动作写清楚，再开始整理。"
        }
    }

    private var statsStrip: some View {
        HStack(spacing: 0) {
            statCell(value: model.planSummary.move, label: "移动")
            statDivider
            statCell(value: model.planSummary.rename, label: "重命名")
            statDivider
            statCell(value: model.planSummary.cleanup, label: "清理")
            statDivider
            statCell(value: model.planSummary.skipped, label: "跳过")
        }
        .frame(height: 58)
        .background(Palette.paper)
        .overlay(alignment: .top) { Rectangle().fill(Palette.rule).frame(height: 1) }
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.rule).frame(height: 1) }
    }

    private func statCell(value: Int, label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("\(value)")
                .font(Typography.statValue)
                .foregroundStyle(Palette.ink)
                .monospacedDigit()
            Text(label)
                .font(Typography.statLabel)
                .foregroundStyle(Palette.muted)
                .tracking(0.5)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18)
    }

    private var statDivider: some View {
        Rectangle()
            .fill(Palette.rule)
            .frame(width: 1)
            .frame(maxHeight: .infinity)
    }

    private var planListHeader: some View {
        HStack {
            Text("序号 / 动作")
                .font(Typography.sectionLabel)
                .foregroundStyle(Palette.muted)
                .tracking(0.4)
            Spacer()
            Text("类型 / 状态")
                .font(Typography.sectionLabel)
                .foregroundStyle(Palette.muted)
                .tracking(0.4)
        }
        .padding(.horizontal, Metric.sheetPadding)
        .padding(.top, 10)
        .padding(.bottom, 7)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.rule).frame(height: 1)
        }
    }

    private var planRows: [FurrowPlanRow] {
        FurrowPlanParser.rows(from: model.planLines)
    }

    private var planList: some View {
        Group {
            if planRows.isEmpty {
                emptyPlanState
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 0) {
                        ForEach(planRows) { row in
                            PlanRowView(row: row)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyPlanState: some View {
        VStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Palette.paper)
                    .frame(width: 54, height: 44)
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(Palette.rule, lineWidth: 1)
                    .frame(width: 54, height: 44)
                VStack(spacing: 4) {
                    ForEach(0..<3, id: \.self) { _ in
                        Rectangle().fill(Palette.rule).frame(width: 26, height: 2)
                    }
                }
                Circle()
                    .fill(Palette.accent)
                    .frame(width: 8, height: 8)
                    .offset(x: 22, y: -18)
            }
            Text("还没有执行计划")
                .font(Typography.bodyStrong)
                .foregroundStyle(Palette.ink)
            Text(model.sourceIsEmpty
                 ? "先选择来源目录，再点「预览方案」把每个动作写清楚。"
                 : "点「预览方案」，把每个动作写清楚。")
                .font(Typography.small)
                .foregroundStyle(Palette.muted)
                .multilineTextAlignment(.center)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(18)
    }

    private var actionRow: some View {
        HStack(spacing: 8) {
            FurrowActionButton(
                title: "执行整理",
                icon: "play.fill",
                kind: .primary,
                isDisabled: model.isBusy || model.sourceIsEmpty
            ) {
                model.requestRun()
            }
            .help("先生成一份计划并确认，再真正改动文件")

            FurrowActionButton(
                title: "预览方案",
                icon: "eye",
                kind: .secondary,
                isDisabled: model.isBusy || model.sourceIsEmpty
            ) {
                model.run(dry: true)
            }
            .help("只生成计划，不改动任何文件")

            Spacer(minLength: 0)

            if model.isRunning {
                FurrowActionButton(
                    title: model.isStopping ? "正在停止…" : "停止",
                    icon: "stop.fill",
                    kind: .destructive,
                    isDisabled: model.isStopping
                ) {
                    model.stop()
                }
            }
        }
        .padding(.horizontal, Metric.sheetPadding)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    private var progressSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("执行进度")
                    .font(Typography.sectionLabel)
                    .foregroundStyle(Palette.ink)
                    .tracking(0.4)
                Spacer()
                Text("\(model.progressDone) / \(model.progressTotal) 项")
                    .font(Typography.statusDetail)
                    .foregroundStyle(Palette.muted)
                    .monospacedDigit()
            }
            FurrowProgressBar(
                progress: model.progressTotal > 0
                    ? Double(model.progressDone) / Double(model.progressTotal)
                    : 0
            )
        }
        .padding(.horizontal, Metric.sheetPadding)
        .padding(.top, 2)
        .padding(.bottom, 12)
    }

    @ViewBuilder
    private var resultBanner: some View {
        if !model.isRunning, let banner = outcomeBanner {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: banner.icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(banner.tint)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(banner.title)
                        .font(Typography.bodyStrong)
                        .foregroundStyle(banner.tint)
                    Text(banner.detail)
                        .font(Typography.small)
                        .foregroundStyle(Palette.ink2)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(banner.tint.opacity(0.10))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(banner.tint.opacity(0.25), lineWidth: 1)
            )
            .padding(.horizontal, Metric.sheetPadding)
            .padding(.bottom, 10)
        }
    }

    private var outcomeBanner: (title: String, detail: String, icon: String, tint: Color)? {
        switch model.outcome {
        case .success(let text):
            if model.lastRunWasDry { return nil }
            return ("整理完成", text, "checkmark.circle.fill", Palette.green)
        case .stopped(let text):
            return ("已停止", text, "stop.circle.fill", Palette.warning)
        case .failure(let text):
            return ("整理失败", text, "exclamationmark.triangle.fill", Palette.danger)
        case .nothing(let text):
            return ("没有可执行项", text, "info.circle.fill", Palette.warning)
        case .hint(let text):
            return ("还差一步", text, "arrow.right.circle.fill", Palette.warning)
        case .idle, .preparing:
            return nil
        }
    }

    private var logSection: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("执行记录")
                    .font(Typography.sectionLabel)
                    .foregroundStyle(Palette.muted)
                    .tracking(0.4)
                Spacer()
                if !model.logs.isEmpty {
                    Button("清空记录") { model.clearPreview() }
                        .buttonStyle(.plain)
                        .font(Typography.link)
                        .foregroundStyle(Palette.green)
                        .underline()
                        .disabled(model.isBusy)
                        .opacity(model.isBusy ? 0.4 : 1)
                }
            }
            .padding(.horizontal, Metric.sheetPadding)
            .padding(.top, 10)
            .padding(.bottom, 6)

            if model.logs.isEmpty {
                Text(model.isBusy
                     ? "等待引擎输出…"
                     : "还没有执行记录。预览与执行的过程会写在这里。")
                    .font(Typography.footnote)
                    .foregroundStyle(Palette.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.horizontal, Metric.sheetPadding)
                    .padding(.bottom, 12)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(model.logs.enumerated()), id: \.offset) { index, line in
                                HStack(alignment: .top, spacing: 8) {
                                    Text(String(format: "%02d", index + 1))
                                        .font(Typography.mono(9.5))
                                        .foregroundStyle(Palette.muted.opacity(0.75))
                                        .frame(width: 20, alignment: .leading)
                                    Text(line)
                                        .font(Typography.log)
                                        .foregroundStyle(logColor(for: line))
                                        .textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 0)
                                }
                                .id(index)
                            }
                        }
                        .padding(.horizontal, Metric.sheetPadding)
                    }
                    .frame(maxHeight: Metric.logListMaxHeight)
                    .onChange(of: model.logs.count) { _, newCount in
                        guard newCount > 0 else { return }
                        withAnimation(.easeOut(duration: 0.18)) {
                            proxy.scrollTo(newCount - 1, anchor: .bottom)
                        }
                    }
                    .frame(maxHeight: .infinity)
                }
                .padding(.bottom, 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func logColor(for line: String) -> Color {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("⚠") || trimmed.hasPrefix("错误") || trimmed.hasPrefix("跳过") {
            return Palette.warning
        }
        if trimmed.hasPrefix("✔") || trimmed.hasPrefix("完成") || trimmed.hasPrefix("预览完成") {
            return Palette.green
        }
        if trimmed.hasPrefix("——") {
            return Palette.muted
        }
        return Palette.ink2
    }

}

// MARK: - 计划清单解析

private struct FurrowPlanRow: Identifiable {
    let id: Int
    let actionIndex: Int?
    let title: String
    let subtitle: String?
    let tag: String?
    let stepLabel: String?
    let isSkipped: Bool
}

private enum FurrowPlanParser {
    static func rows(from lines: [String]) -> [FurrowPlanRow] {
        var out: [FurrowPlanRow] = []
        var actionIndex = 0

        for (lineIndex, raw) in lines.enumerated() {
            let text = raw.trimmingCharacters(in: .whitespaces)
            if text.isEmpty { continue }

            if let (label, title) = section(text) {
                out.append(FurrowPlanRow(
                    id: lineIndex, actionIndex: nil, title: title,
                    subtitle: nil, tag: nil, stepLabel: label, isSkipped: false
                ))
                continue
            }

            if let title = strip(text, prefix: "移动：") {
                actionIndex += 1
                out.append(FurrowPlanRow(
                    id: lineIndex, actionIndex: actionIndex, title: title,
                    subtitle: "收拢到目标目录", tag: "移动", stepLabel: nil, isSkipped: false
                ))
                continue
            }

            if let title = strip(text, prefix: "重命名：") {
                actionIndex += 1
                out.append(FurrowPlanRow(
                    id: lineIndex, actionIndex: actionIndex, title: title,
                    subtitle: "按规则重命名", tag: "重命名", stepLabel: nil, isSkipped: false
                ))
                continue
            }

            if let title = strip(text, prefix: "删除空文件夹：") {
                actionIndex += 1
                out.append(FurrowPlanRow(
                    id: lineIndex, actionIndex: actionIndex, title: title,
                    subtitle: "清理空文件夹", tag: "清理", stepLabel: nil, isSkipped: false
                ))
                continue
            }

            if text.hasPrefix("⚠ 将") {
                actionIndex += 1
                let title = String(text.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                out.append(FurrowPlanRow(
                    id: lineIndex, actionIndex: actionIndex, title: title,
                    subtitle: "冲突或非法，自动跳过", tag: "跳过", stepLabel: nil, isSkipped: true
                ))
                continue
            }

            out.append(FurrowPlanRow(
                id: lineIndex, actionIndex: nil, title: text,
                subtitle: nil, tag: nil, stepLabel: nil, isSkipped: false
            ))
        }
        return out
    }

    private static func section(_ text: String) -> (String, String)? {
        let pairs = [("①", "STEP 01"), ("②", "STEP 02"), ("③", "STEP 03")]
        for (marker, label) in pairs where text.hasPrefix(marker) {
            let title = String(text.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces)
            return (label, title)
        }
        return nil
    }

    private static func strip(_ text: String, prefix: String) -> String? {
        guard text.hasPrefix(prefix) else { return nil }
        return String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
    }
}

private struct PlanRowView: View {
    let row: FurrowPlanRow

    var body: some View {
        if let step = row.stepLabel {
            sectionRow(step)
        } else if let index = row.actionIndex {
            actionRow(index)
        } else {
            noteRow
        }
    }

    private func sectionRow(_ step: String) -> some View {
        HStack(alignment: .center, spacing: 9) {
            Text(step)
                .font(Typography.rowTag)
                .foregroundStyle(Palette.accentInk)
                .tracking(0.5)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Palette.accentSoft)
                )
            Text(row.title)
                .font(Typography.bodyStrong)
                .foregroundStyle(Palette.ink)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 7)
        .background(Palette.paper)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.rule.opacity(0.7)).frame(height: 1)
        }
    }

    private func actionRow(_ index: Int) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Text(String(format: "%02d", index))
                .font(Typography.rowIndex)
                .foregroundStyle(Palette.muted)
                .monospacedDigit()
                .frame(width: 22, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                Text(row.title)
                    .font(Typography.rowTitle)
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let subtitle = row.subtitle {
                    Text(subtitle)
                        .font(Typography.rowSubtitle)
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                if let tag = row.tag {
                    Text(tag)
                        .font(Typography.rowTag)
                        .foregroundStyle(row.isSkipped ? Palette.warning : Palette.green)
                }
                Circle()
                    .fill(row.isSkipped ? Palette.warning : Palette.green)
                    .frame(width: 6, height: 6)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 7)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.rule.opacity(0.7)).frame(height: 1)
        }
    }

    private var noteRow: some View {
        HStack(alignment: .top, spacing: 8) {
            Text("※")
                .font(Typography.rowTag)
                .foregroundStyle(Palette.muted)
            Text(row.title)
                .font(Typography.small)
                .foregroundStyle(Palette.muted)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 7)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.rule.opacity(0.7)).frame(height: 1)
        }
    }
}

// MARK: - 通用小部件

private struct FurrowSplitter: View {
    @Binding var ratio: Double
    let totalWidth: CGFloat
    let leftMin: CGFloat
    let rightMin: CGFloat
    let gap: CGFloat

    @State private var dragStartRatio: Double = 0
    @State private var isDragging = false
    @State private var isHovering = false

    var body: some View {
        ZStack {
            Color.clear
            Rectangle()
                .fill(Palette.rule.opacity(0.65))
                .frame(width: 1)
            Capsule()
                .fill(isDragging ? Palette.accent : Palette.muted.opacity(isHovering ? 0.55 : 0.22))
                .frame(width: 3, height: 42)
        }
        .frame(width: gap)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering
            if hovering {
                NSCursor.resizeLeftRight.set()
            } else {
                NSCursor.arrow.set()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if !isDragging {
                        isDragging = true
                        dragStartRatio = ratio
                    }
                    let available = max(1, totalWidth - Metric.windowPadding * 2 - gap)
                    let minRatio = Double(leftMin) / Double(available)
                    let maxRatio = max(minRatio, 1 - Double(rightMin) / Double(available))
                    let candidate = dragStartRatio + Double(value.translation.width) / Double(available)
                    ratio = min(max(candidate, minRatio), maxRatio)
                }
                .onEnded { _ in
                    isDragging = false
                }
        )
        .help("拖动调整设置区与计划区的宽度（自动记住）")
        .accessibilityLabel("调整设置区与计划区的宽度")
    }
}

private struct FurrowLogSplitter: View {
    @Binding var height: Double
    let minHeight: CGFloat
    let maxHeight: CGFloat

    @State private var dragStartHeight: Double = 0
    @State private var isDragging = false
    @State private var isHovering = false

    var body: some View {
        ZStack {
            Color.clear
            Rectangle()
                .fill(Palette.rule)
                .frame(height: 1)
            Capsule()
                .fill(isDragging ? Palette.accent : Palette.muted.opacity(isHovering ? 0.6 : 0.28))
                .frame(width: 42, height: 4)
        }
        .frame(maxWidth: .infinity)
        .frame(height: Metric.logSplitterHeight)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering
            if hovering {
                NSCursor.resizeUpDown.set()
            } else {
                NSCursor.arrow.set()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if !isDragging {
                        isDragging = true
                        dragStartHeight = height
                    }
                    let candidate = dragStartHeight - Double(value.translation.height)
                    height = min(max(candidate, Double(minHeight)), Double(maxHeight))
                }
                .onEnded { _ in
                    isDragging = false
                }
        )
        .help("拖动调整执行记录高度（自动记住）")
        .accessibilityLabel("调整执行记录高度")
    }
}

private struct FurrowSwitch: View {
    @Binding var isOn: Bool
    var accessibilityLabel: String = ""

    var body: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                isOn.toggle()
            }
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isOn ? Palette.green : Palette.paper3)
                    .frame(width: Metric.switchWidth, height: Metric.switchHeight)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(isOn ? Palette.green : Palette.rule, lineWidth: 1)
                    )
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Palette.paper2)
                    .frame(width: Metric.switchKnob, height: Metric.switchKnob)
                    .shadow(color: Palette.ink.opacity(0.18), radius: 1, x: 0, y: 1)
                    .padding(.horizontal, 3)
            }
            .frame(width: Metric.switchWidth, height: Metric.switchHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(isOn ? "已开启" : "已关闭")
    }
}

private struct FurrowCheckBox: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            HStack(spacing: 7) {
                ZStack {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(isOn ? Palette.accent : Palette.paper2)
                        .frame(width: Metric.checkSize, height: Metric.checkSize)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .stroke(isOn ? Palette.accent : Palette.rule, lineWidth: 1)
                        )
                    if isOn {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Palette.accentInk)
                    }
                }
                Text(title)
                    .font(Typography.checkbox)
                    .foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "已勾选" : "未勾选")
    }
}

private struct FurrowPathField: View {
    let placeholder: String
    @Binding var text: String

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(Typography.input)
            .foregroundStyle(Palette.ink)
            .lineLimit(1)
            .padding(.vertical, 4)
            .padding(.horizontal, 0)
            .overlay(alignment: .bottom) {
                Rectangle().fill(Palette.rule).frame(height: 1)
            }
    }
}

private struct RuleRow: View {
    @Binding var rule: RenameRule
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            RuleField(placeholder: "查找", text: $rule.find)
            Image(systemName: "arrow.right")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(Palette.muted)
            RuleField(placeholder: "替换为", text: $rule.replaceWith)
            Button {
                rule.ignoreCase.toggle()
            } label: {
                Text("Aa")
                    .font(Typography.mono(10.5, .semibold))
                    .foregroundStyle(rule.ignoreCase ? Palette.green : Palette.muted)
                    .frame(width: 28, height: Metric.ruleFieldHeight)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(rule.ignoreCase ? Palette.greenSoft : Palette.paper2)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(rule.ignoreCase ? Palette.green.opacity(0.55) : Palette.rule, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .help("忽略大小写")

            Button(action: onDelete) {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Palette.muted)
                    .frame(width: 28, height: Metric.ruleFieldHeight)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Palette.paper2)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(Palette.rule, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .help("删除这条规则")
        }
    }
}

private struct RuleField: View {
    let placeholder: String
    @Binding var text: String

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(Typography.input)
            .foregroundStyle(Palette.ink)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(height: Metric.ruleFieldHeight)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Palette.paper2)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(Palette.rule, lineWidth: 1)
            )
    }
}

private struct FurrowActionButton: View {
    enum Kind {
        case primary
        case secondary
        case quiet
        case destructive
    }

    let title: String
    var icon: String? = nil
    var kind: Kind = .secondary
    var isDisabled: Bool = false
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 10.5, weight: .semibold))
                }
                Text(title)
                    .font(Typography.button)
                    .lineLimit(1)
            }
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, 14)
            .frame(height: kind == .primary ? Metric.primaryButtonHeight : Metric.buttonHeight)
            .background(
                RoundedRectangle(cornerRadius: Metric.buttonRadius, style: .continuous)
                    .fill(backgroundColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Metric.buttonRadius, style: .continuous)
                    .stroke(borderColor, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: Metric.buttonRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.42 : 1)
        .onHover { hovering in
            isHovering = hovering
        }
    }

    private var foregroundColor: Color {
        switch kind {
        case .primary:
            return isHovering ? Palette.paper2 : Palette.accentInk
        case .secondary:
            return Palette.ink
        case .quiet:
            return Palette.muted
        case .destructive:
            return isHovering ? Palette.paper2 : Palette.danger
        }
    }

    private var backgroundColor: Color {
        switch kind {
        case .primary:
            return isHovering ? Palette.ink : Palette.accent
        case .secondary:
            return isHovering ? Palette.paper3 : Palette.paper2
        case .quiet:
            return isHovering ? Palette.paper3 : .clear
        case .destructive:
            return isHovering ? Palette.danger : Palette.dangerSoft
        }
    }

    private var borderColor: Color {
        switch kind {
        case .primary:
            return isHovering ? Palette.ink : Palette.accent
        case .secondary:
            return Palette.rule
        case .quiet:
            return .clear
        case .destructive:
            return isHovering ? Palette.danger : Palette.danger.opacity(0.35)
        }
    }
}

private struct FurrowProgressBar: View {
    let progress: Double

    var body: some View {
        GeometryReader { geo in
            let clamped = min(max(progress, 0), 1)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Palette.rule.opacity(0.85))
                Capsule()
                    .fill(Palette.green)
                    .frame(width: max(0, geo.size.width * clamped))
            }
        }
        .frame(height: 6)
        .accessibilityLabel("执行进度")
        .accessibilityValue("\(Int(min(max(progress, 0), 1) * 100))%")
    }
}

private struct DashedHairline: View {
    var body: some View {
        GeometryReader { geo in
            Path { path in
                path.move(to: CGPoint(x: 0, y: geo.size.height / 2))
                path.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height / 2))
            }
            .stroke(Palette.rule, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }
    }
}

private struct WindowAccessor: NSViewRepresentable {
    let configure: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window {
                configure(window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            if let window = nsView.window {
                configure(window)
            }
        }
    }
}
