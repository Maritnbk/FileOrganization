import Foundation

/// 整理引擎：编排三个步骤（移动 / 重命名 / 删除空文件夹）的「规划」与「执行」。
///
/// 架构（阶段 2 收敛后）：
///
///     makeSections(opts) ──> [FileOp]  ──┬──> plan(opts)   格式化成预览文本
///                                        └──> apply(ops)   翻译成文件系统调用
///
/// 预览与执行共用同一份 `[FileOp]`，所以「预览说要做 N 件事」与「实际做了 N 件事」
/// 在结构上不可能漂移（D6 的根因修法）。三个步骤各自是独立的纯规划单元
/// （`MoveStep` / `RenameStep` / `CleanupStep`），本类只负责串联与落盘。
///
/// `@unchecked Sendable`：所有存储属性都是 `let`，`log` 是 `@Sendable`；
/// 唯一跨越线程的是调用方提供的日志闭包，其线程安全性由调用方保证
/// （`EngineEvent` 流式接口会自动满足这一点）。
final class OrganizerEngine: @unchecked Sendable {
    /// 日志出口。用 `let` + `@Sendable` 而非可变闭包，避免后台线程改到一半被换掉。
    let log: @Sendable (String) -> Void

    /// 「停止」信号（D10）。默认永远返回 false，所以不关心取消的调用方不必传它。
    /// 引擎在每个文件操作**之前**查一次：停止后不再动任何文件。
    let isCancelled: @Sendable () -> Bool

    /// 删空夹时移到废纸篓（可恢复）还是直接抹掉（D10）。
    ///
    /// 放在引擎上而不是 `OrganizeOptions` 里：它不改变「计划做什么」，
    /// 只改变「怎么删」，所以不该出现在预览/计划数据里。
    let trashDeletions: Bool

    private let scanner = FileTreeScanner()
    private let fm = FileManager.default

    init(log: @escaping @Sendable (String) -> Void = { _ in },
         isCancelled: @escaping @Sendable () -> Bool = { false },
         trashDeletions: Bool = true) {
        self.log = log
        self.isCancelled = isCancelled
        self.trashDeletions = trashDeletions
    }

    /// 文件最终所处的文件夹：移动开启时为目标文件夹（默认=源），否则为源文件夹。
    func landingFolder(for opts: OrganizeOptions) -> URL {
        opts.moveEnabled ? (opts.moveDestination ?? opts.source) : opts.source
    }

    // MARK: - 规划

    /// 分步骤的计划。保留分节是为了让日志/预览仍然按「①②③」组织，
    /// 同时执行顺序天然是「先移动、再重命名、最后清理」。
    struct PlanSections {
        var move = OrganizePlan()
        var rename = OrganizePlan()
        var cleanup = OrganizePlan()
        /// 重命名作用域（移动之后的位置）。缓存下来，日志里的「共 N 个文件」才不会
        /// 因为执行时磁盘已经变了而算出另一个数。
        var renameTargets: [URL] = []

        /// 按执行顺序排列的全部操作。
        var ops: [FileOp] { move.ops + rename.ops + cleanup.ops }
        /// 全部跳过项（移动冲突 → 重命名非法/冲突 → 删除失败）。
        var skipped: [String] { move.skipped + rename.skipped + cleanup.skipped }
    }

    /// 一次性算出三个步骤的全部操作。
    ///
    /// 步骤之间通过 `VirtualFS` 传递「上一步做完之后的状态」：
    /// 重命名判断冲突时看到的是「文件已经搬进目标文件夹」的视图，
    /// 因此 `src/x/ad01@a.mp4` 与 `src/y/a.mp4` 这种「搬完就撞名」的情况
    /// 在预览阶段就能被发现，而不是执行到一半才跳过。
    func makeSections(_ opts: OrganizeOptions) throws -> PlanSections {
        guard fm.fileExists(atPath: opts.source.path) else {
            throw OrganizeError.sourceMissing(opts.source.path)
        }
        try validateDestination(opts)

        var sections = PlanSections()
        let landing = landingFolder(for: opts)
        let sameRoot = scanner.isSameFolder(landing, opts.source)
        var fs = VirtualFS(scanner: scanner)

        if opts.moveEnabled && !(opts.moveFoldersToo && sameRoot) {
            sections.move = try MoveStep(scanner: scanner).plan(opts, landing: landing)
            fs.apply(sections.move.ops)
        }

        if opts.renameEnabled {
            let step = RenameStep(scanner: scanner)
            sections.renameTargets = step.targets(opts, landing: landing, moveOps: sections.move.ops)
            sections.rename = step.planForFiles(sections.renameTargets,
                                                rules: opts.renameRules,
                                                includeExtensions: opts.renameIncludeExtensions,
                                                uppercase: opts.renameUppercase, fs: fs)
            fs.apply(sections.rename.ops)
        }

        if opts.deleteEmptyEnabled {
            // 被搬走或被改名的项目，其旧路径都视为「已不存在」。
            let movedOut = Set((sections.move.ops + sections.rename.ops)
                .map { $0.source.standardizedFileURL.path })
            sections.cleanup = CleanupStep(scanner: scanner).plan(
                under: opts.source,
                movedOut: movedOut,
                protecting: protectedFolders(opts, landing: landing))
        }
        return sections
    }

    /// 公开的计划接口：展平成单一 `OrganizePlan`。
    func makePlan(_ opts: OrganizeOptions) throws -> OrganizePlan {
        let sections = try makeSections(opts)
        return OrganizePlan(ops: sections.ops, skipped: sections.skipped)
    }

    // MARK: - 执行

    @discardableResult
    func run(_ opts: OrganizeOptions) throws -> OrganizeResult {
        guard fm.fileExists(atPath: opts.source.path) else {
            throw OrganizeError.sourceMissing(opts.source.path)
        }
        try validateDestination(opts)

        let landing = landingFolder(for: opts)
        let sameRoot = scanner.isSameFolder(landing, opts.source)

        // 目标文件夹必须先存在，规划阶段才能看到它、也才能判断同名冲突。
        if opts.moveEnabled && !fm.fileExists(atPath: landing.path) {
            try fm.createDirectory(at: landing, withIntermediateDirectories: true)
        }

        let sections = try makeSections(opts)
        var result = OrganizeResult()
        var unavailable = Set<String>()      // 移动失败的目标路径：后续重命名不再重复报错

        if opts.moveEnabled {
            log("▶ 步骤① 移动文件 → \(landing.path)")
            if opts.moveFoldersToo && sameRoot {
                log("   ℹ️ 源与目标相同，文件夹无需移动（「同时移动文件夹」仅对自定义目标生效）")
            } else {
                // 先记录冲突跳过，再执行移动：这样 summary 里的跳过数才是完整的
                for s in sections.move.skipped {
                    result.skipped.append(s)
                    log("  ⚠ \(s)")
                }
                apply(sections.move.ops, to: &result, unavailable: &unavailable)
                log("  ✔ 移动 \(result.moved) 项"
                    + (sections.move.skipped.isEmpty ? "" : "（跳过 \(sections.move.skipped.count) 项）"))
            }
        }

        // 停止后不再进入下一步：否则「只搬了一半」的文件会被后续重命名当成完整结果处理（D10）。
        if opts.renameEnabled && !result.cancelled {
            log("▶ 步骤② 重命名文件（范围：\(renameScopeDescription(opts, landing: landing, count: sections.renameTargets.count))）")
            for s in sections.rename.skipped {
                result.skipped.append(s)
                log("  ⚠ \(s)")
            }
            apply(sections.rename.ops, to: &result, unavailable: &unavailable)
            log("  ✔ 重命名 \(result.renamed) 项")
        }

        if opts.deleteEmptyEnabled && !result.cancelled {
            log("▶ 步骤③ 删除空文件夹（范围：\(opts.source.path)）")
            for s in sections.cleanup.skipped {
                result.skipped.append(s)
                log("  ⚠ \(s)")
            }
            apply(sections.cleanup.ops, to: &result, unavailable: &unavailable)
            log("  ✔ 删除空文件夹 \(result.deletedEmptyFolders) 个")
        }

        if result.cancelled {
            log("⏹ 已停止：未执行的项目保持原样")
        }
        log(result.summary)
        return result
    }

    /// 把操作翻译成文件系统调用。单个操作失败只影响它自己，不影响其余操作。
    ///
    private func apply(_ ops: [FileOp], to result: inout OrganizeResult,
                       unavailable: inout Set<String>) {
        for op in ops {
            // 每个操作前查一次停止信号：点了「停止」之后不再动任何文件（D10）。
            if isCancelled() {
                result.cancelled = true
                break
            }
            switch op {
            case .move(let from, let to):
                do {
                    try fm.moveItem(at: from, to: to)
                    result.moved += 1
                    if result.moved <= 200 { log("  · 移动 \(scanner.describe(from))") }
                } catch {
                    // 记下「这个目标位置没有东西」，后续指向它的重命名不再重复报错
                    unavailable.insert(to.standardizedFileURL.path)
                    let msg = "跳过（移动失败）：\(from.lastPathComponent) — \(error.localizedDescription)"
                    result.skipped.append(msg)
                    log("  ⚠ \(msg)")
                }

            case .rename(let from, let to):
                // 该文件所在的移动已经失败并上报过，不必再报一次「重命名失败」
                if unavailable.contains(from.standardizedFileURL.path) { continue }
                do {
                    try performRename(from: from, to: to)
                    result.renamed += 1
                    if result.renamed <= 200 {
                        log("  · \(from.lastPathComponent) → \(to.lastPathComponent)")
                    }
                } catch {
                    let msg = "跳过（重命名失败）：\(from.lastPathComponent) — \(error.localizedDescription)"
                    result.skipped.append(msg)
                    log("  ⚠ \(msg)")
                }

            case .removeDirectory(let dir):
                do {
                    if trashDeletions {
                        // 走废纸篓：删错了还能从「废纸篓」拖回来（D10）。
                        var trashed: NSURL?
                        try fm.trashItem(at: dir, resultingItemURL: &trashed)
                        if let trashed { result.trashed.append(trashed as URL) }
                    } else {
                        try fm.removeItem(at: dir)
                    }
                    result.deletedEmptyFolders += 1
                    if result.deletedEmptyFolders <= 200 {
                        log("  · \(trashDeletions ? "移到废纸篓" : "删除空文件夹") \(dir.path)")
                    }
                } catch {
                    var msg = "跳过（\(trashDeletions ? "移到废纸篓" : "删除")失败）：\(dir.path) — \(error.localizedDescription)"
                    if trashDeletions {
                        // 废纸篓不可用（无用户会话、外接卷、权限不足）时给出可操作的建议，
                        // 而不是让用户面对一堆「失败」却不知道能关掉这个开关。
                        msg += "；可在步骤③关闭「移到废纸篓」后直接删除"
                    }
                    result.skipped.append(msg)
                    log("  ⚠ \(msg)")
                }
            }
        }
    }

    /// 执行一次改名。仅大小写不同的改名要绕两步临时名（D7）。
    private func performRename(from: URL, to: URL) throws {
        let caseOnly = from.lastPathComponent.compare(to.lastPathComponent,
                                                      options: [.caseInsensitive]) == .orderedSame
        guard caseOnly else {
            try fm.moveItem(at: from, to: to)
            return
        }
        // 大小写不敏感卷（如默认 APFS）上仅改大小写会被视为「同名」，用临时名两步改名绕过。
        // 第二步失败时必须回滚，不能把用户文件留在临时名下（D7）。
        let tmp = from.deletingLastPathComponent()
            .appendingPathComponent(".__fileorganizer_tmp_\(UUID().uuidString)")
        try fm.moveItem(at: from, to: tmp)
        do {
            try fm.moveItem(at: tmp, to: to)
        } catch {
            try? fm.moveItem(at: tmp, to: from)
            throw error
        }
    }

    // MARK: - 预览（干跑，不改动任何文件）

    /// 把分步骤计划排版成预览文本。这里只做排版，不做任何决策。
    private func previewLines(_ sections: PlanSections, opts: OrganizeOptions) -> [String] {
        let landing = landingFolder(for: opts)
        let sameRoot = scanner.isSameFolder(landing, opts.source)
        var lines: [String] = []

        if opts.moveEnabled {
            lines.append("① 移动文件（→ \(landing.path)）")
            if !fm.fileExists(atPath: landing.path) {
                lines.append("   ⚠ 目标文件夹不存在，将自动创建")
            }
            if opts.moveFoldersToo && sameRoot {
                lines.append("   源与目标相同，文件夹无需移动（「同时移动文件夹」仅对自定义目标生效）")
            } else {
                lines.append(contentsOf: sections.move.ops.map { "   \($0.previewText)" })
                lines.append(contentsOf: sections.move.skipped.map { "   ⚠ 将\($0)" })
                if sections.move.isEmpty { lines.append("   无需要移动的项目") }
            }
        }

        if opts.renameEnabled {
            lines.append("② 重命名文件（范围：\(renameScopeDescription(opts, landing: landing, count: sections.renameTargets.count))）")
            lines.append(contentsOf: sections.rename.ops.map { "   \($0.previewText)" })
            lines.append(contentsOf: sections.rename.skipped.map { "   ⚠ 将\($0)" })
            if sections.rename.isEmpty { lines.append("   无需要重命名的文件") }
        }

        if opts.deleteEmptyEnabled {
            lines.append("③ 删除空文件夹（范围：\(opts.source.path)）")
            lines.append(contentsOf: sections.cleanup.ops.map { "   \($0.previewText)" })
            lines.append(contentsOf: sections.cleanup.skipped.map { "   ⚠ 将\($0)" })
            if sections.cleanup.isEmpty { lines.append("   无空文件夹") }
        }

        return lines
    }

    /// 把计划格式化成人类可读的文本。
    func plan(_ opts: OrganizeOptions) throws -> [String] {
        let sections = try makeSections(opts)
        return previewLines(sections, opts: opts)
    }

    /// 一次扫描同时拿到结构化计划和预览文本。
    /// 原生界面需要展示统计与计划清单，避免为了两份数据重复遍历目录。
    func planWithPreview(_ opts: OrganizeOptions) throws -> (plan: OrganizePlan, lines: [String]) {
        let sections = try makeSections(opts)
        let plan = OrganizePlan(ops: sections.ops, skipped: sections.skipped)
        return (plan, previewLines(sections, opts: opts))
    }

    // MARK: - 流式接口（D9）

    /// 后台执行并把日志、预览、结果作为事件流交给调用方。
    ///
    /// 相比「后台线程往可变数组里 append + 定时 flush 回主线程」，这里的顺序、
    /// 结束状态与错误传播都由语言保证，不再依赖时序巧合。
    /// `cancellation`：调用方持有的「停止」令牌。置位后引擎在下一个操作前停下，
    /// 已完成的动作保留，未做的项目一个都不动（D10）。
    static func stream(_ opts: OrganizeOptions, dryRun: Bool,
                       cancellation: CancellationToken? = nil,
                       trashDeletions: Bool = true) -> AsyncThrowingStream<EngineEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                let engine = OrganizerEngine(
                    log: { continuation.yield(.log($0)) },
                    isCancelled: {
                        if cancellation?.isCancelled == true { return true }
                        // 消费者提前结束（例如关窗）时，也当作停止处理。
                        return Task<Never, Never>.isCancelled
                    },
                    trashDeletions: trashDeletions)
                do {
                    if dryRun {
                        continuation.yield(.log("—— 预览开始（不会改动任何文件）——"))
                        let result = try engine.planWithPreview(opts)
                        continuation.yield(.preview(result.lines))
                        let total = result.plan.ops.count + result.plan.skipped.count
                        continuation.yield(.log("—— 预览结束，共 \(total) 条操作 ——"))
                    } else {
                        continuation.yield(.finished(try engine.run(opts)))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - 参数校验

    /// 目标不得是源的上级目录：否则移动会把文件散到源之外，删除会波及无关区域。
    /// 源 = 目标（默认「整理自身」）是合法的，不算上级。
    private func validateDestination(_ opts: OrganizeOptions) throws {
        guard let dest = opts.moveDestination?.standardizedFileURL else { return }
        let src = opts.source.standardizedFileURL
        guard src.path != dest.path else { return }
        if src.path.hasPrefix(dest.path + "/") {
            throw OrganizeError.invalidDestination(dest.path)
        }
    }

    /// 删除空文件夹时必须保护、绝不清除的目录。
    private func protectedFolders(_ opts: OrganizeOptions, landing: URL) -> [URL] {
        var out = [landing]
        if let d = opts.moveDestination { out.append(d) }
        return out
    }

    // MARK: - 兼容入口（保留给测试与「只做某一步」的调用方）

    /// 步骤① 的计划，投影成 `MovePlan`。
    func prepareMoves(_ opts: OrganizeOptions, landing: URL) throws -> MovePlan {
        let plan = try MoveStep(scanner: scanner).plan(opts, landing: landing)
        var out = MovePlan()
        for op in plan.ops {
            if case .move(let from, let to) = op { out.perform.append((from, to)) }
        }
        out.skipped = plan.skipped
        return out
    }

    /// 只对某个文件夹做重命名（不移动、不清理）。
    func renameFiles(in scope: URL, rules: [RenameRule], includeExtensions: Bool,
                     uppercase: Bool, skipped: inout [String]) throws -> Int {
        guard fm.fileExists(atPath: scope.path) else { return 0 }
        let files = (try? scanner.collectFiles(under: scope)) ?? []
        let plan = RenameStep(scanner: scanner).planForFiles(
            files, rules: rules, includeExtensions: includeExtensions,
            uppercase: uppercase, fs: VirtualFS(scanner: scanner))
        var result = OrganizeResult()
        var unavailable = Set<String>()
        apply(plan.ops, to: &result, unavailable: &unavailable)
        skipped.append(contentsOf: plan.skipped)
        skipped.append(contentsOf: result.skipped)
        return result.renamed
    }

    /// 只做步骤③（不移动、不重命名）。删除方式跟随引擎的 `trashDeletions`。
    @discardableResult
    func deleteEmptyFolders(under root: URL, protecting: [URL] = [],
                            skipped: inout [String]) -> Int {
        let plan = CleanupStep(scanner: scanner).plan(under: root, movedOut: [], protecting: protecting)
        var result = OrganizeResult()
        var unavailable = Set<String>()
        apply(plan.ops, to: &result, unavailable: &unavailable)
        skipped.append(contentsOf: result.skipped)
        return result.deletedEmptyFolders
    }

    /// 重命名范围的人话描述，日志与预览共用，避免两处措辞漂移。
    private func renameScopeDescription(_ opts: OrganizeOptions, landing: URL, count: Int) -> String {
        if scanner.isSameFolder(landing, opts.source) {
            return "\(opts.source.path)（整个源文件夹，共 \(count) 个文件）"
        }
        return "本次移入目标文件夹的 \(count) 个文件"
    }

    // MARK: - 工具

    /// 递归收集某文件夹下的所有文件（不含文件夹；跳过隐藏文件与包内容）。
    func collectFiles(under root: URL) throws -> [URL] {
        try scanner.collectFiles(under: root)
    }
}
