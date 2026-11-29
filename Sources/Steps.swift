import Foundation

// MARK: - 只读文件系统访问

/// 规划阶段需要的只读文件系统能力。
///
/// 集中在一处有两个好处：
/// 1. 三个步骤（移动 / 重命名 / 清理）共用同一套「什么算目录」「什么算系统垃圾」的判定，
///    不会再出现「预览用 `.skipsHiddenFiles`、执行用 `[]`」这类口径不一致（D6 第二处）。
/// 2. 将来要注入故障做回滚测试，只需要替换这一个结构体。
struct FileTreeScanner {
    var fm: FileManager = .default

    func isSymbolicLink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink ?? false
    }

    /// 是否为真实目录。符号链接一律不算目录，避免遍历时跟随到源文件夹之外（D8）。
    func isDirectory(_ url: URL) -> Bool {
        if isSymbolicLink(url) { return false }
        return (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
    }

    func fileExists(_ url: URL) -> Bool {
        fm.fileExists(atPath: url.path)
    }

    /// 系统垃圾文件：`.DS_Store`、AppleDouble（`._*`）、`.localized`，不影响「为空」判定。
    func isSystemJunk(_ name: String) -> Bool {
        name == ".DS_Store" || name == ".localized" || name.hasPrefix("._")
    }

    func isSameFolder(_ a: URL, _ b: URL) -> Bool {
        a.standardizedFileURL.path == b.standardizedFileURL.path
    }

    /// 大小写敏感的「目录中是否已有同名条目」判断。
    /// 默认 APFS 大小写不敏感，`fileExists` 区分不了 `abc` 与 `ABC`，改大小写时会被误判成冲突。
    func entryExists(_ url: URL) -> Bool {
        let parent = url.deletingLastPathComponent()
        let name = url.lastPathComponent
        guard let entries = try? fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil) else {
            return fm.fileExists(atPath: url.path)
        }
        return entries.contains { $0.lastPathComponent == name }
    }

    /// 递归收集某文件夹下的所有文件（不含文件夹；跳过隐藏文件与包内容）。
    /// 符号链接按「链接本身」处理：不跟随、当文件对待（D8）。
    func collectFiles(under root: URL) throws -> [URL] {
        var out: [URL] = []
        guard let en = fm.enumerator(at: root,
                                     includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                     options: [.skipsHiddenFiles, .skipsPackageDescendants]) else {
            return []
        }
        for case let url as URL in en {
            if isSymbolicLink(url) || !isDirectory(url) {
                out.append(url)
            }
        }
        return out.sorted { $0.path < $1.path }
    }

    /// 某文件夹的顶层项目（文件与文件夹），按路径排序。
    func topLevelItems(of root: URL) throws -> [URL] {
        let children = try fm.contentsOfDirectory(at: root,
                                                  includingPropertiesForKeys: nil,
                                                  options: [.skipsHiddenFiles])
        return children.sorted { $0.path < $1.path }
    }

    /// 直接子项（不过滤隐藏文件——删除空文件夹时必须看见 `.DS_Store` 才能判定它算不算内容）。
    func children(of dir: URL) -> [URL] {
        (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey],
                                     options: [])) ?? []
    }

    /// 日志里给项目加一句人话说明（符号链接容易被误认成普通文件）。
    func describe(_ url: URL) -> String {
        isSymbolicLink(url) ? "\(url.lastPathComponent)（符号链接）" : url.lastPathComponent
    }
}

// MARK: - 虚拟文件系统

/// 规划阶段的「叠加层」：在真实磁盘状态之上，叠加「前面步骤已经做过的改动」。
///
/// 为什么需要它：如果重命名步骤直接读磁盘，它看到的是**还没移动**的旧状态。
/// 例如 `src/x/ad01@a.mp4`（要改成 `a.mp4`）与 `src/y/a.mp4`（要搬到目标根目录）——
/// 磁盘上 `目标/a.mp4` 此刻不存在，预览就会说「改名没问题」，
/// 而实际执行时移动已经完成，`a.mp4` 就在那里，改名只能跳过。预览与执行再次漂移。
///
/// 有了这一层，三个步骤都对着「上一步执行完之后」的状态做判断，预览才真正等于执行。
struct VirtualFS {
    let scanner: FileTreeScanner
    private(set) var removed: Set<String> = []
    private(set) var added: [String: Bool] = [:]     // path -> isDirectory

    init(scanner: FileTreeScanner) {
        self.scanner = scanner
    }

    /// `fileExists` 语义（大小写不敏感）。
    func exists(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        if added[path] != nil { return true }
        if removed.contains(path) { return false }
        return scanner.fileExists(url)
    }

    /// 大小写敏感的「同名条目已存在」判断。
    func entryExists(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        if added[path] != nil { return true }
        if removed.contains(path) { return false }
        return scanner.entryExists(url)
    }

    mutating func apply(_ op: FileOp) {
        switch op {
        case .move(let from, let to), .rename(let from, let to):
            removed.insert(from.standardizedFileURL.path)
            added[to.standardizedFileURL.path] = scanner.isDirectory(from)
        case .removeDirectory(let dir):
            removed.insert(dir.standardizedFileURL.path)
        }
    }

    mutating func apply(_ ops: [FileOp]) {
        for op in ops { apply(op) }
    }
}

// MARK: - 纯函数：重命名名字计算与校验

/// 重命名规则的名字计算与结果校验。
/// 全部是纯函数：给定同样的输入永远得到同样的输出，可以脱离文件系统单独测（D4）。
enum RenameCalculator {
    /// 按规则依次应用（每条规则的输出是下一条的输入），再按需处理扩展名与大写。
    static func renamedName(_ name: String, rules: [RenameRule],
                            includeExtensions: Bool, uppercase: Bool) -> String {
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
                newBase = newBase.replacingOccurrences(of: r.find, with: r.replaceWith,
                                                       options: [.caseInsensitive])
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

    /// 校验重命名结果是否是一个合法文件名。
    static func validate(_ newName: String, from oldName: String) -> Result<String, RenameIssue> {
        if newName.isEmpty || newName.trimmingCharacters(in: .whitespaces).isEmpty {
            return .failure(.empty)
        }
        if newName == "." || newName == ".." {
            return .failure(.reservedName)
        }
        for c in ["/", ":", "\0"] where newName.contains(c) {
            return .failure(.illegalCharacter(c))
        }
        if newName.utf8.count > 255 {
            return .failure(.tooLong(newName.utf8.count))
        }
        // 原本不是隐藏文件，规则却让它以「.」开头 → 会在 Finder 里消失
        if newName.hasPrefix(".") && !oldName.hasPrefix(".") {
            return .failure(.becameHidden)
        }
        return .success(newName)
    }
}

// MARK: - 步骤① 移动

/// 把源文件夹里的文件（或连同文件夹）搬到目标文件夹根目录，同名不覆盖。
struct MoveStep {
    let scanner: FileTreeScanner

    func plan(_ opts: OrganizeOptions, landing: URL) throws -> OrganizePlan {
        var plan = OrganizePlan()
        var claimed = Set<String>()
        let landingPath = landing.standardizedFileURL.path
        let destPath = opts.moveDestination?.standardizedFileURL.path
        let sameRoot = scanner.isSameFolder(landing, opts.source)

        // 注意：这里必须比较 `.path` 字符串，不能用 `URL ==`。
        // `contentsOfDirectory` 返回的目录 URL 形如 `file:///…/out/`（末尾带斜杠），
        // 而 `URL(fileURLWithPath:)` 造出来的 `file:///…/out` 不带斜杠；
        // `URL ==` 比的是完整 absoluteString，于是同一个文件夹会判定为不相等——
        // 结果目标文件夹自己被列为「待移动项」，执行时必然失败（D11）。
        func consider(_ item: URL) {
            let itemPath = item.standardizedFileURL.path
            if itemPath == destPath || itemPath == landingPath { return }      // 目的地文件夹本身
            let parentPath = item.deletingLastPathComponent().standardizedFileURL.path
            // 已经在目标根目录：源=目标时这是正常状态（文件本来就在原位），不算跳过；
            // 目标≠源时说明它已被搬过一次，也无需再动。
            if parentPath == landingPath { return }
            let name = item.lastPathComponent
            if claimed.contains(name) {
                plan.skipped.append("跳过（同名冲突）：\(item.path)")
                return
            }
            let to = landing.appendingPathComponent(name)
            if scanner.fileExists(to) {
                plan.skipped.append("跳过（目标已存在同名项目）：\(item.path)")
                return
            }
            claimed.insert(name)
            plan.ops.append(.move(from: item, to: to))
        }

        if opts.moveFoldersToo {
            if sameRoot {
                // 源=目标：文件夹「移动」到自身毫无意义，明确按无操作处理（D3 方案 A）
                return plan
            }
            // 只移动源文件夹的顶层项目（文件与文件夹），整体搬迁，避免嵌套重复移动
            for c in try scanner.topLevelItems(of: opts.source) {
                consider(c)
            }
        } else {
            // 只移动文件：递归收集源文件夹下所有文件，提到目标根目录
            for f in try scanner.collectFiles(under: opts.source) {
                consider(f)
            }
        }
        return plan
    }
}

// MARK: - 步骤② 重命名

/// 对本次操作涉及的文件应用重命名规则，先算决策再执行（D4 / D6）。
struct RenameStep {
    let scanner: FileTreeScanner

    /// 重命名作用域（D1）。
    ///
    /// - 源 = 目标（默认「整理自身」）：整个源文件夹里的文件都属于本次操作，
    ///   包括本来就在根目录、因此不需要移动的那些。此时不存在「误改别人的文件」问题，
    ///   因为用户选中的就是这些文件。
    /// - 源 ≠ 目标：只能改**本次真正移入目标的那批文件**，目标里原有的文件一律不碰。
    ///
    /// 关键：返回的是**移动之后**的位置。源=目标时，子文件夹里的文件会被搬到根目录，
    /// 若仍按移动前的旧路径去改名，就会「改一个已经不存在的文件」。
    /// 所以要把「被搬走的那些」换成它们的落点，其余留在原处。
    func targets(_ opts: OrganizeOptions, landing: URL, moveOps: [FileOp]) -> [URL] {
        let movedTo = moveOps.compactMap { $0.destination }
        guard scanner.isSameFolder(landing, opts.source) else { return movedTo }

        let movedFrom = Set(moveOps.map { $0.source.standardizedFileURL.path })
        let staying = ((try? scanner.collectFiles(under: opts.source)) ?? [])
            .filter { !movedFrom.contains($0.standardizedFileURL.path) }
        return staying + movedTo
    }

    func plan(_ opts: OrganizeOptions, landing: URL, moveOps: [FileOp], fs: VirtualFS) -> OrganizePlan {
        let files = targets(opts, landing: landing, moveOps: moveOps)
        return planForFiles(files, rules: opts.renameRules,
                            includeExtensions: opts.renameIncludeExtensions,
                            uppercase: opts.renameUppercase, fs: fs)
    }

    /// 核心决策：先校验结果合法性，再判定同批 / 已有文件冲突。
    func planForFiles(_ files: [URL], rules: [RenameRule], includeExtensions: Bool,
                      uppercase: Bool, fs: VirtualFS) -> OrganizePlan {
        var plan = OrganizePlan()
        let rules = rules.filter { !$0.find.isEmpty }
        var claimed = Set<String>()

        for url in files {
            let name = url.lastPathComponent
            let newName = RenameCalculator.renamedName(name, rules: rules,
                                                       includeExtensions: includeExtensions,
                                                       uppercase: uppercase)
            guard newName != name else { continue }
            let to = url.deletingLastPathComponent().appendingPathComponent(newName)

            if case .failure(let issue) = RenameCalculator.validate(newName, from: name) {
                plan.skipped.append("跳过（重命名结果非法）：\(name) → \(newName)（\(issue.localizedDescription)）")
                continue
            }
            let key = to.standardizedFileURL.path
            if claimed.contains(key) {
                plan.skipped.append("跳过（重命名冲突）：\(name) → \(newName)（同批已有同名目标）")
            } else if fs.entryExists(to) {
                plan.skipped.append("跳过（重命名冲突）：\(name) → \(newName)")
            } else {
                claimed.insert(key)
                plan.ops.append(.rename(from: url, to: to))
            }
        }
        return plan
    }
}

// MARK: - 步骤③ 删除空文件夹

/// 自底向上找出「删掉也不会丢内容」的空文件夹。
///
/// 「空」的口径与移动步骤保持一致：`.DS_Store`、AppleDouble、`.localized` 这类系统垃圾
/// 不算内容；已经被移动步骤搬走的项目也不算内容（`movedOut`）。
struct CleanupStep {
    let scanner: FileTreeScanner

    func plan(under root: URL, movedOut: Set<String>, protecting: [URL]) -> OrganizePlan {
        var plan = OrganizePlan()
        let rootStd = root.standardizedFileURL.path
        let protected = Set(protecting.map { $0.standardizedFileURL.path })

        /// 返回「这个目录删掉是否安全」。为真时把删除操作追加进计划（后序 = 先删深层）。
        @discardableResult
        func walk(_ dir: URL) -> Bool {
            var hasSurvivingFile = false
            var hasSurvivingDir = false
            for c in scanner.children(of: dir) {
                if scanner.isSystemJunk(c.lastPathComponent) { continue }   // 系统垃圾不算内容
                if movedOut.contains(c.standardizedFileURL.path) { continue } // 已被搬走
                if scanner.isDirectory(c) {
                    if walk(c) {
                        plan.ops.append(.removeDirectory(c))
                    } else {
                        hasSurvivingDir = true
                    }
                } else {
                    hasSurvivingFile = true
                }
            }
            return !hasSurvivingFile && !hasSurvivingDir
                && dir.standardizedFileURL.path != rootStd
                && !protected.contains(dir.standardizedFileURL.path)
        }

        _ = walk(root)
        return plan
    }
}
