import Foundation

/// 整理引擎：实现三个步骤（移动 / 重命名 / 删除空文件夹）与预览（干跑）。
/// 逻辑与 workflow/ 下三个 Automator 工作流对齐，并支持自定义源/目标文件夹与自定义规则。
final class OrganizerEngine {
    var log: (String) -> Void

    init(log: @escaping (String) -> Void = { _ in }) {
        self.log = log
    }

    private let fm = FileManager.default

    /// 文件最终所处的文件夹：移动开启时为目标文件夹（默认=源），否则为源文件夹。
    func landingFolder(for opts: OrganizeOptions) -> URL {
        opts.moveEnabled ? (opts.moveDestination ?? opts.source) : opts.source
    }

    // MARK: - 执行

    @discardableResult
    func run(_ opts: OrganizeOptions) throws -> OrganizeResult {
        guard fm.fileExists(atPath: opts.source.path) else {
            throw OrganizeError.sourceMissing(opts.source.path)
        }
        var result = OrganizeResult()
        let landing = landingFolder(for: opts)

        if opts.moveEnabled {
            log("▶ 步骤① 移动文件 → \(landing.path)")
            if !fm.fileExists(atPath: landing.path) {
                try fm.createDirectory(at: landing, withIntermediateDirectories: true)
            }
            let moves = try prepareMoves(opts, landing: landing)
            for m in moves {
                do {
                    try fm.moveItem(at: m.from, to: m.to)
                    result.moved += 1
                    if moves.count <= 200 {
                        log("  · 移动 \(m.from.lastPathComponent)")
                    }
                } catch {
                    let msg = "跳过（移动失败）：\(m.from.lastPathComponent) — \(error.localizedDescription)"
                    result.skipped.append(msg)
                    log("  ⚠ \(msg)")
                }
            }
            log("  ✔ 移动 \(result.moved) 项" + (result.skipped.isEmpty ? "" : "（跳过 \(result.skipped.count) 项）"))
        }

        if opts.renameEnabled {
            log("▶ 步骤② 重命名文件（范围：\(landing.path)）")
            let renamed = try renameFiles(in: landing, rules: opts.renameRules,
                                          includeExtensions: opts.renameIncludeExtensions,
                                          uppercase: opts.renameUppercase,
                                          skipped: &result.skipped)
            result.renamed = renamed
            log("  ✔ 重命名 \(renamed) 项")
        }

        if opts.deleteEmptyEnabled {
            log("▶ 步骤③ 删除空文件夹（范围：\(opts.source.path)）")
            let deleted = deleteEmptyFolders(under: opts.source, skipped: &result.skipped)
            result.deletedEmptyFolders = deleted
            log("  ✔ 删除空文件夹 \(deleted) 个")
        }

        log(result.summary)
        return result
    }

    // MARK: - 预览（干跑，不改动任何文件）

    func plan(_ opts: OrganizeOptions) throws -> [String] {
        guard fm.fileExists(atPath: opts.source.path) else {
            throw OrganizeError.sourceMissing(opts.source.path)
        }
        var lines: [String] = []
        let landing = landingFolder(for: opts)
        var movedOut = Set<String>() // 预览中被移走的完整路径

        if opts.moveEnabled {
            lines.append("① 移动文件（→ \(landing.path)）")
            if !fm.fileExists(atPath: landing.path) {
                lines.append("   ⚠ 目标文件夹不存在，将自动创建")
            }
            let moves = try prepareMoves(opts, landing: landing)
            if moves.isEmpty {
                lines.append("   无需要移动的项目")
            } else {
                for m in moves {
                    lines.append("   移动：\(m.from.path)")
                    movedOut.insert(m.from.path)
                }
            }
        }

        if opts.renameEnabled {
            lines.append("② 重命名文件（范围：\(landing.path)）")
            let items = try renamePreview(in: landing, rules: opts.renameRules,
                                          includeExtensions: opts.renameIncludeExtensions,
                                          uppercase: opts.renameUppercase)
            if items.isEmpty {
                lines.append("   无需要重命名的文件")
            } else {
                for (old, new) in items {
                    lines.append("   重命名：\(old) → \(new)")
                }
            }
        }

        if opts.deleteEmptyEnabled {
            lines.append("③ 删除空文件夹（范围：\(opts.source.path)）")
            let toDelete = deletableEmptyFolders(under: opts.source, movedOut: movedOut)
            if toDelete.isEmpty {
                lines.append("   无空文件夹")
            } else {
                for d in toDelete {
                    lines.append("   删除空文件夹：\(d.path)")
                }
            }
        }

        return lines
    }

    // MARK: - 步骤① 移动

    /// 计算需要移动的项目（含冲突跳过逻辑），返回 (源, 目标) 对。
    func prepareMoves(_ opts: OrganizeOptions, landing: URL) throws -> [(from: URL, to: URL)] {
        var result: [(URL, URL)] = []
        var claimed = Set<String>()
        let landingStd = landing.standardizedFileURL
        let destRoot = opts.moveDestination?.standardizedFileURL

        func consider(_ item: URL) {
            let itemStd = item.standardizedFileURL
            if itemStd == destRoot || itemStd == landingStd { return }            // 目的地文件夹本身
            let parent = item.deletingLastPathComponent().standardizedFileURL
            if parent == landingStd { return }                                    // 已位于目标根目录
            let name = item.lastPathComponent
            if claimed.contains(name) {
                log("  ⚠ 跳过（同名冲突）：\(item.path)")
                return
            }
            let to = landing.appendingPathComponent(name)
            if fm.fileExists(atPath: to.path) {
                log("  ⚠ 跳过（目标已存在同名项目）：\(item.path)")
                return
            }
            claimed.insert(name)
            result.append((item, to))
        }

        if opts.moveFoldersToo {
            // 只移动源文件夹的顶层项目（文件与文件夹），整体搬迁，避免嵌套重复移动
            let children = try fm.contentsOfDirectory(at: opts.source,
                                                      includingPropertiesForKeys: nil,
                                                      options: [.skipsHiddenFiles])
            for c in children.sorted(by: { $0.path < $1.path }) {
                consider(c)
            }
        } else {
            // 只移动文件：递归收集源文件夹下所有文件，提到目标根目录
            let files = try collectFiles(under: opts.source)
            for f in files {
                consider(f)
            }
        }
        return result
    }

    // MARK: - 步骤② 重命名

    func renameFiles(in scope: URL, rules: [RenameRule], includeExtensions: Bool,
                     uppercase: Bool, skipped: inout [String]) throws -> Int {
        let rules = rules.filter { !$0.find.isEmpty }
        guard fm.fileExists(atPath: scope.path) else { return 0 }
        let files = try collectFiles(under: scope)
        var renamed = 0
        for url in files {
            let name = url.lastPathComponent
            let newName = renamedName(name, rules: rules, includeExtensions: includeExtensions, uppercase: uppercase)
            guard newName != name else { continue }
            let parent = url.deletingLastPathComponent()
            let to = parent.appendingPathComponent(newName)
            // 大小写敏感的精确判断：仅大小写不同的改名不算冲突
            // （fileExists 在大小写不敏感卷上会把 "abc.mp4" 与 "ABC.mp4" 视为同一个文件）
            if entryExists(to) {
                let msg = "跳过（重命名冲突）：\(name) → \(newName)"
                skipped.append(msg)
                log("  ⚠ \(msg)")
                continue
            }
            do {
                let caseOnlyRename = name.compare(newName, options: [.caseInsensitive]) == .orderedSame
                if caseOnlyRename {
                    // 大小写不敏感卷（如默认 APFS）上仅改大小写会被视为“同名”，
                    // 用临时名两步改名绕过
                    let tmp = parent.appendingPathComponent(".__fileorganizer_tmp_\(UUID().uuidString)")
                    try fm.moveItem(at: url, to: tmp)
                    try fm.moveItem(at: tmp, to: to)
                } else {
                    try fm.moveItem(at: url, to: to)
                }
                renamed += 1
                if renamed <= 200 {
                    log("  · \(name) → \(newName)")
                }
            } catch {
                let msg = "跳过（重命名失败）：\(name) — \(error.localizedDescription)"
                skipped.append(msg)
                log("  ⚠ \(msg)")
            }
        }
        return renamed
    }

    /// 大小写敏感的“目录中是否已有同名条目”判断。
    private func entryExists(_ url: URL) -> Bool {
        let parent = url.deletingLastPathComponent()
        let name = url.lastPathComponent
        guard let entries = try? fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil) else {
            return fm.fileExists(atPath: url.path)
        }
        return entries.contains { $0.lastPathComponent == name }
    }

    /// 预览重命名，返回 (原名, 新名) 列表。
    private func renamePreview(in scope: URL, rules: [RenameRule], includeExtensions: Bool,
                               uppercase: Bool) throws -> [(String, String)] {
        let rules = rules.filter { !$0.find.isEmpty }
        guard fm.fileExists(atPath: scope.path) else { return [] }
        let files = try collectFiles(under: scope)
        var out: [(String, String)] = []
        for url in files {
            let name = url.lastPathComponent
            let newName = renamedName(name, rules: rules, includeExtensions: includeExtensions, uppercase: uppercase)
            guard newName != name else { continue }
            out.append((name, newName))
        }
        return out
    }

    private func renamedName(_ name: String, rules: [RenameRule], includeExtensions: Bool,
                             uppercase: Bool) -> String {
        var base = name
        var ext = ""
        if !includeExtensions {
            let ns = name as NSString
            ext = ns.pathExtension
            base = ns.deletingPathExtension
        }
        var newBase = base
        for r in rules where !r.find.isEmpty {
            if r.ignoreCase {
                newBase = newBase.replacingOccurrences(of: r.find, with: r.replaceWith, options: [.caseInsensitive])
            } else {
                newBase = newBase.replacingOccurrences(of: r.find, with: r.replaceWith)
            }
        }
        if uppercase {
            newBase = newBase.uppercased()
        }
        if includeExtensions {
            return newBase
        }
        return ext.isEmpty ? newBase : newBase + "." + ext
    }

    // MARK: - 步骤③ 删除空文件夹

    /// 递归删除空文件夹（从最深开始），绝不删除根目录本身。
    /// 「空」指不含任何真实内容：`.DS_Store`、AppleDouble（`._*`）、`.localized` 等系统垃圾文件不影响判定
    /// （与预览一致——移动步骤会跳过隐藏文件，若把它们算作内容，被 Finder 浏览过的文件夹永远不会被删除）。
    @discardableResult
    func deleteEmptyFolders(under root: URL, skipped: inout [String]) -> Int {
        var count = 0

        @discardableResult
        func walk(_ dir: URL) -> Bool {
            let children = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [])) ?? []
            for c in children {
                let isDir = (try? c.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                if isDir {
                    if walk(c) {
                        do {
                            try fm.removeItem(at: c)
                            count += 1
                        } catch {
                            let msg = "跳过（删除失败）：\(c.path) — \(error.localizedDescription)"
                            skipped.append(msg)
                            log("  ⚠ \(msg)")
                        }
                    }
                }
            }
            let remains = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [])) ?? []
            let hasRealContent = remains.contains { !isSystemJunk($0.lastPathComponent) }
            return !hasRealContent && dir.standardizedFileURL != root.standardizedFileURL
        }

        _ = walk(root)
        return count
    }

    /// 系统垃圾文件：`.DS_Store`、AppleDouble（`._*`）、`.localized`，不影响「为空」判定。
    private func isSystemJunk(_ name: String) -> Bool {
        name == ".DS_Store" || name == ".localized" || name.hasPrefix("._")
    }

    /// 预览：当前为空、或因为文件被移走而变空的文件夹列表。
    private func deletableEmptyFolders(under root: URL, movedOut: Set<String>) -> [URL] {
        var result: [URL] = []

        @discardableResult
        func walk(_ dir: URL) -> Bool {
            var hasSurvivingFile = false
            var hasSurvivingDir = false
            let children = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
            for c in children {
                let isDir = (try? c.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                if isDir {
                    if movedOut.contains(c.path) { continue }
                    let deletable = walk(c)
                    if deletable {
                        result.append(c)
                    } else {
                        hasSurvivingDir = true
                    }
                } else {
                    if !movedOut.contains(c.path) {
                        hasSurvivingFile = true
                    }
                }
            }
            return !hasSurvivingFile && !hasSurvivingDir
                && dir.standardizedFileURL != root.standardizedFileURL
        }

        _ = walk(root)
        return result
    }

    // MARK: - 工具

    /// 递归收集某文件夹下的所有文件（不含文件夹；跳过隐藏文件、符号链接子目录与包内容）。
    func collectFiles(under root: URL) throws -> [URL] {
        var out: [URL] = []
        guard let en = fm.enumerator(at: root,
                                     includingPropertiesForKeys: [.isDirectoryKey],
                                     options: [.skipsHiddenFiles, .skipsPackageDescendants]) else {
            return []
        }
        for case let url as URL in en {
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            if !isDir {
                out.append(url)
            }
        }
        return out.sorted { $0.path < $1.path }
    }
}