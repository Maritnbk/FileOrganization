import Foundation

// 文件整理 - headless 自测
// 在临时目录构造样本，根据当前 App 状态验证：
//   ① 移动文件（默认无预设规则时不移名、只提根/删空夹）
//   ② 重命名（自定义规则：冲突跳过 / 忽略大小写 / 扩展名开关 / 字母大写）
//   ③ 删除空文件夹（系统垃圾文件不算内容）

var failed = 0
func check(_ cond: Bool, _ msg: String) {
    if cond {
        print("  ✔ \(msg)")
    } else {
        print("  ✘ FAIL: \(msg)")
        failed += 1
    }
}

func exists(_ url: URL) -> Bool {
    FileManager.default.fileExists(atPath: url.path)
}

/// 大小写敏感地列出目录条目（APFS 默认大小写不敏感，exists 无法区分 "abc" 与 "ABC"）。
func entries(_ dir: URL) -> Set<String> {
    Set((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?
        .map { $0.lastPathComponent } ?? [])
}

func makeTree(_ root: URL) throws {
    let fm = FileManager.default
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    let sub1 = root.appendingPathComponent("电影A")
    let sub2 = root.appendingPathComponent("剧集B")
    let subdeep = sub1.appendingPathComponent("深层")
    let sub3 = root.appendingPathComponent("空夹A")
    let sub3n = sub3.appendingPathComponent("空夹内层")
    for d in [sub1, sub2, subdeep, sub3, sub3n] {
        try fm.createDirectory(at: d, withIntermediateDirectories: true)
    }
    // 带广告文本的文件（在子文件夹中；App 无预设规则，默认不会自动清理）
    try "data1".write(to: sub1.appendingPathComponent("ad01@movie_a.mp4"), atomically: true, encoding: .utf8)
    try "data2".write(to: sub2.appendingPathComponent("ad02@movie_b.mp4"), atomically: true, encoding: .utf8)
    try "data3".write(to: subdeep.appendingPathComponent("x.txt"), atomically: true, encoding: .utf8)
    try "data4".write(to: root.appendingPathComponent("ad03@top.mp4"), atomically: true, encoding: .utf8)
    // 同名冲突样本：两个子文件夹里有同名文件
    let dup1 = root.appendingPathComponent("冲突1")
    let dup2 = root.appendingPathComponent("冲突2")
    try fm.createDirectory(at: dup1, withIntermediateDirectories: true)
    try fm.createDirectory(at: dup2, withIntermediateDirectories: true)
    try "dup-a".write(to: dup1.appendingPathComponent("same.mp4"), atomically: true, encoding: .utf8)
    try "dup-b".write(to: dup2.appendingPathComponent("same.mp4"), atomically: true, encoding: .utf8)
    // 只含 .DS_Store 的文件夹视为空（会被删除）；.DS_Store 本身不参与移动
    let onlyJunk = root.appendingPathComponent("外表空但有隐藏文件")
    try fm.createDirectory(at: onlyJunk, withIntermediateDirectories: true)
    try "junk".write(to: onlyJunk.appendingPathComponent(".DS_Store"), atomically: true, encoding: .utf8)
}

// MARK: - 测试1：默认整理（无预设规则）

func test1_default_no_preset_rules() throws {
    print("\n== 测试1：默认整理（无预设规则：只移动 + 删空夹，不改名） ==")
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("org-test-\(UUID().uuidString)")
    let src = tmp.appendingPathComponent("src")
    try makeTree(src)

    // 当前默认：规则列表为空（无预设），大写关闭
    let engine = OrganizerEngine(log: { print("    \($0)") }, trashDeletions: false)
    let opts = OrganizeOptions(source: src, renameRules: [])
    let result = try engine.run(opts)

    check(result.moved == 4, "移动 4 项（movie_a、movie_b、x.txt、冲突同名取其一；根目录 top.mp4 已在根不重复移动），实际 \(result.moved)")
    check(result.renamed == 0, "无预设规则 → 重命名 0 项，实际 \(result.renamed)")

    let root = src
    // 广告文本原样保留（没有预设规则就不会被清理）
    check(exists(root.appendingPathComponent("ad01@movie_a.mp4")), "ad01@movie_a.mp4 提到根目录，广告文本原样保留")
    check(exists(root.appendingPathComponent("ad02@movie_b.mp4")), "ad02@movie_b.mp4 提到根目录，广告文本原样保留")
    check(exists(root.appendingPathComponent("ad03@top.mp4")), "ad03@top.mp4 已在根目录，不动")
    check(exists(root.appendingPathComponent("x.txt")), "x.txt（深层）已提到根目录")

    // 同名冲突：两个 same.mp4 只有一个被移动
    let sameCount = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        .filter { $0.lastPathComponent == "same.mp4" }.count
    check(sameCount == 1, "同名文件冲突只移动一个（不覆盖），实际 \(sameCount) 个")

    // 空文件夹清理
    check(!exists(root.appendingPathComponent("电影A")), "电影A（被掏空）已删除")
    check(!exists(root.appendingPathComponent("剧集B")), "剧集B（被掏空）已删除")
    check(!exists(root.appendingPathComponent("深层")), "深层（被掏空）已删除")
    check(!exists(root.appendingPathComponent("空夹A")), "空夹A 已删除")
    check(!exists(root.appendingPathComponent("空夹内层")), "空夹内层 已删除")
    check(!exists(root.appendingPathComponent("外表空但有隐藏文件")), "只含 .DS_Store 的文件夹视为空，已删除")
    check(exists(root), "源文件夹本身不被删除")

    try? FileManager.default.removeItem(at: tmp)
}

// MARK: - 测试2：自定义规则重命名

func test2_custom_rules_rename() throws {
    print("\n== 测试2：自定义规则（冲突跳过 / 忽略大小写 / 扩展名开关） ==")
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("org-test-\(UUID().uuidString)")
    let scope = tmp.appendingPathComponent("scope")
    try FileManager.default.createDirectory(at: scope, withIntermediateDirectories: true)
    // 目标名已存在 → 冲突跳过
    try "old".write(to: scope.appendingPathComponent("a@x.mp4"), atomically: true, encoding: .utf8)
    try "exist".write(to: scope.appendingPathComponent("ax.mp4"), atomically: true, encoding: .utf8)
    // @ 只在扩展名里：默认不应替换扩展名
    try "ext".write(to: scope.appendingPathComponent("b.mp4@"), atomically: true, encoding: .utf8)
    // 大小写不同的匹配：规则默认忽略大小写
    try "case".write(to: scope.appendingPathComponent("ABc.mp4"), atomically: true, encoding: .utf8)

    var skipped: [String] = []
    let engine = quietEngine()

    // 规则：@ → 空串，默认不连扩展名
    let n1 = try engine.renameFiles(in: scope, rules: [RenameRule(find: "@", replaceWith: "")],
                                    includeExtensions: false, uppercase: false, skipped: &skipped)
    check(n1 == 0, "默认不替换扩展名：a@x.mp4 冲突跳过、b.mp4@ 不变（重命名 0 项），实际 \(n1)")
    check(skipped.contains { $0.hasPrefix("跳过（重命名冲突）") }, "a@x.mp4 → ax.mp4 冲突被跳过")
    check(exists(scope.appendingPathComponent("ax.mp4")), "冲突的目标 ax.mp4 未被覆盖")
    check(exists(scope.appendingPathComponent("b.mp4@")), "b.mp4@（@ 在扩展名里）保持原样")

    // 连扩展名：b.mp4@ → b.mp4
    var skipped2: [String] = []
    let n2 = try engine.renameFiles(in: scope, rules: [RenameRule(find: "@", replaceWith: "")],
                                    includeExtensions: true, uppercase: false, skipped: &skipped2)
    check(n2 == 1, "开启「连同扩展名」后 b.mp4@ → b.mp4，实际 \(n2)")
    check(exists(scope.appendingPathComponent("b.mp4")) && !exists(scope.appendingPathComponent("b.mp4@")), "扩展名中的 @ 已替换")

    // 忽略大小写：规则 abc→X 匹配 ABc.mp4
    var skipped3: [String] = []
    let n3 = try engine.renameFiles(in: scope, rules: [RenameRule(find: "abc", replaceWith: "X")],
                                    includeExtensions: false, uppercase: false, skipped: &skipped3)
    let names = entries(scope)
    check(n3 == 1, "忽略大小写：ABc.mp4 → X.mp4（重命名 1 项），实际 \(n3)")
    check(names.contains("X.mp4") && !names.contains("ABc.mp4"), "ABc.mp4 已按大小写不敏感规则改名为 X.mp4")

    try? FileManager.default.removeItem(at: tmp)
}

// MARK: - 测试3：移动至自定义目标文件夹（与自定义规则组合）

func test3_custom_destination() throws {
    print("\n== 测试3：移动到不同目标文件夹（自定义规则同步生效） ==")
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("org-test-\(UUID().uuidString)")
    let src = tmp.appendingPathComponent("src")
    let dest = tmp.appendingPathComponent("dest")
    try makeTree(src)

    let engine = quietEngine()
    let opts = OrganizeOptions(source: src, moveEnabled: true,
                               moveDestination: dest,
                               renameEnabled: true, renameRules: [
                                   RenameRule(find: "ad01@", replaceWith: ""),
                                   RenameRule(find: "ad03@", replaceWith: ""),
                               ],
                               deleteEmptyEnabled: false)
    _ = try engine.run(opts)

    check(exists(dest.appendingPathComponent("movie_a.mp4")), "文件移动到自定义目标文件夹 dest/movie_a.mp4（规则清理后）")
    check(exists(dest.appendingPathComponent("ad02@movie_b.mp4")), "dest/ad02@movie_b.mp4（未添加 ad02 规则 → 原名保留）")
    check(exists(dest.appendingPathComponent("top.mp4")), "dest/top.mp4（规则清理后）")
    check(exists(src), "源文件夹仍在")
    try? FileManager.default.removeItem(at: tmp)
}

// MARK: - 测试4：预览（干跑）

func test4_plan_dry_run() throws {
    print("\n== 测试4：预览（干跑）不改动文件 ==")
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("org-test-\(UUID().uuidString)")
    let src = tmp.appendingPathComponent("src")
    try makeTree(src)
    let before = try FileManager.default.contentsOfDirectory(at: src, includingPropertiesForKeys: nil).count

    let engine = quietEngine()
    let lines = try engine.plan(OrganizeOptions(source: src, renameRules: []))
    check(!lines.isEmpty, "预览输出非空（\(lines.count) 行）")
    let after = try FileManager.default.contentsOfDirectory(at: src, includingPropertiesForKeys: nil).count
    check(before == after, "预览后目录条目数不变（\(before) == \(after)）")

    try? FileManager.default.removeItem(at: tmp)
}

// MARK: - 测试5：删除空文件夹与系统垃圾文件

func test5_delete_empty_behaviors() throws {
    print("\n== 测试5：删除空文件夹与系统垃圾文件的处理 ==")
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("org-test-\(UUID().uuidString)")
    let src = tmp.appendingPathComponent("src")
    let fm = FileManager.default
    try fm.createDirectory(at: src, withIntermediateDirectories: true)

    // dirA：只含 .DS_Store → 视为空，删除
    let dirA = src.appendingPathComponent("夹A")
    try fm.createDirectory(at: dirA, withIntermediateDirectories: true)
    try "a".write(to: dirA.appendingPathComponent(".DS_Store"), atomically: true, encoding: .utf8)

    // dirB：只含多种系统垃圾文件 → 视为空，删除
    let dirB = src.appendingPathComponent("夹B")
    try fm.createDirectory(at: dirB, withIntermediateDirectories: true)
    try "b1".write(to: dirB.appendingPathComponent(".DS_Store"), atomically: true, encoding: .utf8)
    try "b2".write(to: dirB.appendingPathComponent("._AppleDouble"), atomically: true, encoding: .utf8)
    try "b3".write(to: dirB.appendingPathComponent(".localized"), atomically: true, encoding: .utf8)

    // dirC：.DS_Store + 真实文件 → 有真实内容，保留
    let dirC = src.appendingPathComponent("夹C")
    try fm.createDirectory(at: dirC, withIntermediateDirectories: true)
    try "c1".write(to: dirC.appendingPathComponent(".DS_Store"), atomically: true, encoding: .utf8)
    try "c2".write(to: dirC.appendingPathComponent("真的文件.txt"), atomically: true, encoding: .utf8)

    // dirD：真正空 → 删除；含嵌套空夹
    let dirD = src.appendingPathComponent("夹D")
    try fm.createDirectory(at: dirD, withIntermediateDirectories: true)
    let dirDn = dirD.appendingPathComponent("夹D内层")
    try fm.createDirectory(at: dirDn, withIntermediateDirectories: true)

    // 只跑步骤③（关闭移动与重命名）
    var skipped: [String] = []
    let engine = OrganizerEngine(log: { print("    \($0)") }, trashDeletions: false)
    let deleted = engine.deleteEmptyFolders(under: src, skipped: &skipped)

    check(!exists(dirA), "只含 .DS_Store 的夹A 已删除")
    check(!exists(dirB), "只含 .DS_Store/._*/.localized 的夹B 已删除")
    check(exists(dirC), "含真实文件的夹C 保留（含 .DS_Store 也不删）")
    check(exists(dirC.appendingPathComponent("真的文件.txt")), "夹C 内的真实文件完好")
    check(!exists(dirD), "夹D（空）已删除")
    check(!exists(dirDn), "夹D内层（空）已删除")
    check(deleted == 4, "共删除 4 个（夹A、夹B、夹D、夹D内层），实际 \(deleted)")
    check(exists(src), "源文件夹本身不被删除")

    try? FileManager.default.removeItem(at: tmp)
}

// MARK: - 测试6：字母改为大写（含与自定义规则组合）

func test6_rename_uppercase() throws {
    print("\n== 测试6：字母改为大写 ==")
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("org-test-\(UUID().uuidString)")
    let scope = tmp.appendingPathComponent("scope")
    try FileManager.default.createDirectory(at: scope, withIntermediateDirectories: true)
    try "a".write(to: scope.appendingPathComponent("abc.mp4"), atomically: true, encoding: .utf8)
    try "b".write(to: scope.appendingPathComponent("mix_Name.mov"), atomically: true, encoding: .utf8)
    try "c".write(to: scope.appendingPathComponent("movie_ad01@lower.mp4"), atomically: true, encoding: .utf8)
    try "d".write(to: scope.appendingPathComponent("TXT.txt"), atomically: true, encoding: .utf8)

    var skipped: [String] = []
    let engine = quietEngine()

    // 无规则、仅大写：默认不改扩展名（注意：APFS 大小写不敏感，必须用精确条目判断）
    let n1 = try engine.renameFiles(in: scope, rules: [], includeExtensions: false,
                                    uppercase: true, skipped: &skipped)
    var names = entries(scope)
    check(n1 == 3, "仅大写重命名 3 项（abc、mix_Name、movie_ad01…；TXT 已是大写不变），实际 \(n1)")
    check(names.contains("ABC.mp4") && !names.contains("abc.mp4"), "abc.mp4 → ABC.mp4（扩展名保持小写）")
    check(names.contains("MIX_NAME.mov") && !names.contains("mix_Name.mov"), "mix_Name.mov → MIX_NAME.mov")
    check(names.contains("MOVIE_AD01@LOWER.mp4") && !names.contains("movie_ad01@lower.mp4"), "movie_ad01@lower.mp4 → MOVIE_AD01@LOWER.mp4（扩展名不动）")
    check(names.contains("TXT.txt"), "TXT.txt 已是全大写，不重命名")

    // 规则 + 大写：先清理广告文本再转大写
    var skipped2: [String] = []
    let n2 = try engine.renameFiles(in: scope, rules: [RenameRule(find: "ad01@", replaceWith: "")],
                                    includeExtensions: false, uppercase: true, skipped: &skipped2)
    names = entries(scope)
    check(n2 == 1, "规则+大写重命名 1 项，实际 \(n2)")
    check(names.contains("MOVIE_LOWER.mp4") && !names.contains("MOVIE_AD01@LOWER.mp4"), "清理广告后转大写 → MOVIE_LOWER.mp4")

    // 连同扩展名：扩展名也大写（仅大小写变化，验证两步改名；4 个文件的扩展名都会大写）
    var skipped3: [String] = []
    let n3 = try engine.renameFiles(in: scope, rules: [], includeExtensions: true,
                                    uppercase: true, skipped: &skipped3)
    names = entries(scope)
    check(n3 == 4, "连同扩展名大写 4 项（扩展名一并大写），实际 \(n3)")
    check(names.contains("ABC.MP4") && !names.contains("ABC.mp4"), "ABC.mp4 → ABC.MP4（扩展名一并大写）")
    check(names.contains("MIX_NAME.MOV"), "MIX_NAME.mov → MIX_NAME.MOV")
    check(names.contains("MOVIE_LOWER.MP4"), "MOVIE_LOWER.mp4 → MOVIE_LOWER.MP4")
    check(names.contains("TXT.TXT"), "TXT.txt → TXT.TXT")

    try? FileManager.default.removeItem(at: tmp)
}

// ============================================================
// 以下为边界测试：对应《改进实施文档》第 3 节缺陷编号 D1–D8
// 阶段 0 的用途是「在未修复的代码上确认它们失败」。
// ============================================================

// MARK: - 测试7：重命名作用域（D1）

/// 目标文件夹里原本就存在、本次并未移动的文件，不应被重命名规则波及。
func test7_rename_scope_excludes_preexisting_destination_files() throws {
    print("\n== 测试7：重命名不波及目标文件夹原有文件（D1） ==")
    let sb = Sandbox("d1")
    defer { sb.cleanup() }

    sb.write("src/ad01@movie.mp4", "a")
    // 目标里已有用户自己的文件，本次整理完全没碰它
    sb.write("dest/ad99@我的笔记.mp4", "n")

    let engine = quietEngine()
    _ = try engine.run(OrganizeOptions(
        source: sb.url("src"),
        moveDestination: sb.url("dest"),
        renameRules: [RenameRule(find: "ad", replaceWith: ""),
                      RenameRule(find: "@", replaceWith: "")],
        deleteEmptyEnabled: false
    ))

    let names = sb.names("dest")
    check(names.contains("01movie.mp4"), "移入的 ad01@movie.mp4 按规则改名，实际 \(names.sorted())")
    check(names.contains("ad99@我的笔记.mp4"),
          "目标里原有的 ad99@我的笔记.mp4 必须保持原名，实际 \(names.sorted())")
}

/// 源 = 目标（默认「整理自身」）时，根目录里本来就不需要移动的文件也必须被重命名。
/// 这是 D1 修复过程中真实引入过一次的回归：重命名作用域错设成「本次移动过的文件」，
/// 导致根目录文件被漏改。
func test7b_same_root_renames_files_already_at_root() throws {
    print("\n== 测试7b：源=目标时根目录文件也参与重命名（D1 回归） ==")
    let sb = Sandbox("d1b")
    defer { sb.cleanup() }

    sb.write("src/ad01@movie.mp4", "a")     // 已在根目录：不会被移动
    sb.write("src/子夹/ad02@notes.mp4", "b") // 会被提到根目录

    let engine = quietEngine()
    let result = try engine.run(OrganizeOptions(
        source: sb.url("src"),
        renameRules: [RenameRule(find: "ad01@", replaceWith: "01"),
                      RenameRule(find: "ad02@", replaceWith: "02")],
        deleteEmptyEnabled: false
    ))

    let names = sb.names("src")
    check(names.contains("01movie.mp4"),
          "根目录里的 ad01@movie.mp4 必须被重命名（它本来就在根目录、无需移动），实际 \(names.sorted())")
    check(names.contains("02notes.mp4"),
          "移入根目录的 ad02@notes.mp4 必须被重命名，实际 \(names.sorted())")
    check(result.renamed == 2, "应重命名 2 项，实际 \(result.renamed)")
}

// MARK: - 测试8：目标文件夹保护（D2）

/// 目标文件夹即使为空，也不能被「删除空文件夹」步骤删掉。
func test8_destination_folder_is_never_deleted() throws {
    print("\n== 测试8：目标文件夹不被删空夹步骤删除（D2） ==")
    let sb = Sandbox("d2a")
    defer { sb.cleanup() }

    sb.write("src/a.mp4", "a")
    sb.mkdir("src/整理后")   // 目标 = 源内部的空目录（UI 允许这种组合）

    let engine = quietEngine()
    let result = try engine.run(OrganizeOptions(
        source: sb.url("src"),
        moveEnabled: false,
        moveDestination: sb.url("src/整理后"),
        renameEnabled: false,
        deleteEmptyEnabled: true
    ))

    check(sb.exists("src/整理后"), "目标文件夹必须仍然存在（结果：删除空夹 \(result.deletedEmptyFolders) 个）")
}

/// 目标文件夹不能是源文件夹的上级目录，否则移动/删除都会越界。
func test8b_rejects_destination_above_source() throws {
    print("\n== 测试8b：拒绝「目标是源的上级目录」（D2） ==")
    let sb = Sandbox("d2b")
    defer { sb.cleanup() }

    sb.write("src/a.mp4", "a")
    let src = sb.url("src")
    let above = sb.root

    var thrown = false
    do {
        _ = try quietEngine().run(OrganizeOptions(
            source: src,
            moveDestination: above,
            renameEnabled: false,
            deleteEmptyEnabled: false
        ))
    } catch {
        thrown = true
    }
    check(thrown, "目标为源上级目录时应抛错并中止（当前直接执行了）")
}

// MARK: - 测试9：「同时移动文件夹」语义（D3）

/// 源 = 目标时，该开关应给出明确说明，而不是「无需要移动的项目」。
func test9_move_folders_too_same_root_is_explicit_noop() throws {
    print("\n== 测试9：moveFoldersToo 在源=目标时的行为（D3） ==")
    let sb = Sandbox("d3a")
    defer { sb.cleanup() }

    let src = sb.mkdir("src")
    sb.write("src/夹1/a.mp4", "a")
    sb.write("src/夹2/b.mp4", "b")

    let capture = LogCapture()
    let engine = capture.engine()
    let opts = OrganizeOptions(source: src, moveFoldersToo: true,
                               renameEnabled: false, deleteEmptyEnabled: false)
    let lines = try engine.plan(opts)
    let text = lines.joined(separator: "\n")

    check(text.contains("源与目标相同") || text.contains("无需移动"),
          "预览应明确说明「源与目标相同，文件夹无需移动」，实际输出：\(lines)")
    check(!text.contains("无需要移动的项目"),
          "不应笼统地说「无需要移动的项目」（会让用户以为程序坏了）")

    let result = try engine.run(opts)
    check(result.moved == 0 && sb.exists("src/夹1") && sb.exists("src/夹2"),
          "源=目标时不搬文件夹是正确的，但必须说清楚（moved=\(result.moved)）")
}

/// 目标 ≠ 源时，「同时移动文件夹」必须真的搬文件夹（回归保护）。
func test9b_move_folders_too_custom_dest_moves_folders() throws {
    print("\n== 测试9b：目标≠源时 moveFoldersToo 正常搬运（D3 回归） ==")
    let sb = Sandbox("d3b")
    defer { sb.cleanup() }

    sb.write("src/夹1/a.mp4", "a")
    sb.write("src/夹2/b.mp4", "b")

    let engine = quietEngine()
    let opts = OrganizeOptions(source: sb.url("src"), moveDestination: sb.url("dest"),
                               moveFoldersToo: true, renameEnabled: false, deleteEmptyEnabled: false)
    let moves = try engine.prepareMoves(opts, landing: sb.url("dest"))
    check(moves.count == 2, "目标≠源时应计划移动 2 个文件夹，实际 \(moves.count)")

    let result = try engine.run(opts)
    check(result.moved == 2, "实际移动 2 项，实际 \(result.moved)")
    check(sb.exists("dest/夹1/a.mp4") && sb.exists("dest/夹2/b.mp4"), "文件夹连同内容一起搬到目标")
}

// MARK: - 测试10：重命名结果校验（D4）

/// 规则把文件名删空 / 删成隐藏文件时，必须在预览阶段告警，且不产生坏名。
func test10_rename_result_validation() throws {
    print("\n== 测试10：重命名结果合法性校验（D4） ==")
    let sb = Sandbox("d4")
    defer { sb.cleanup() }

    sb.write("src/movie.mp4", "1")     // 删掉 "movie" → ".mp4"（隐藏文件）
    sb.write("src/README", "2")        // 删掉 "README" → 空文件名

    let engine = quietEngine()
    let opts = OrganizeOptions(source: sb.url("src"), moveEnabled: false,
                               renameEnabled: true,
                               renameRules: [RenameRule(find: "movie", replaceWith: ""),
                                             RenameRule(find: "README", replaceWith: "")],
                               deleteEmptyEnabled: false)
    let lines = try engine.plan(opts)
    let text = lines.joined(separator: "\n")

    check(text.contains("隐藏") || text.contains("空"),
          "预览应警告规则会产生隐藏名/空名，实际输出：\(lines)")

    let result = try engine.run(opts)
    let names = sb.names("src")
    check(!names.contains(".mp4"), "不得产生隐藏文件 .mp4，实际 \(names.sorted())")
    check(names.contains("README"), "README 的规则会把名字删空 → 应跳过并保留原名，实际 \(names.sorted())")
    check(result.renamed == 0, "非法结果应全部跳过（不落盘），实际 renamed=\(result.renamed)")
    check(result.skipped.count == 2,
          "两个文件都应因结果非法被跳过，实际 skipped=\(result.skipped.count)：\(result.skipped)")
}

// MARK: - 测试11：移动冲突统计（D5）

/// 移动阶段因同名冲突被跳过的项目，必须计入 skipped 与 summary。
func test11_move_conflicts_are_reported() throws {
    print("\n== 测试11：移动冲突计入统计与预览（D5） ==")
    let sb = Sandbox("d5")
    defer { sb.cleanup() }

    for (folder, content) in [("A", "a"), ("B", "b"), ("C", "c")] {
        sb.write("src/\(folder)/same.mp4", content)
    }

    let capture = LogCapture()
    let engine = capture.engine()
    let opts = OrganizeOptions(source: sb.url("src"), renameEnabled: false, deleteEmptyEnabled: false)

    let lines = try engine.plan(opts)
    let planText = lines.joined(separator: "\n")
    check(planText.contains("跳过"),
          "预览应提示哪些项将被跳过，实际输出：\(lines)")

    let result = try engine.run(opts)
    check(result.moved == 1, "只应移动 1 个 same.mp4，实际 \(result.moved)")
    check(result.skipped.count == 2, "2 个冲突应计入 skipped，实际 \(result.skipped.count)")
    check(result.summary.contains("跳过"), "summary 应包含「跳过 N 项」，实际：\(result.summary)")
}

// MARK: - 测试12：预览与执行一致性（D6）

/// 预览列出的条目数必须等于执行的实际账目（移动+改名+删夹+跳过）。
func test12_plan_matches_execution() throws {
    print("\n== 测试12：预览条目数 == 执行账目（D6） ==")
    let sb = Sandbox("d6a")
    defer { sb.cleanup() }

    // 混合场景：深层文件、同名冲突、改名、空文件夹各一份
    sb.write("src/电影A/ad01@movie_a.mp4", "a")
    sb.write("src/电影A/深层/x.txt", "x")
    sb.write("src/冲突1/same.mp4", "1")
    sb.write("src/冲突2/same.mp4", "2")
    sb.mkdir("src/空夹")

    let engine = quietEngine()
    let opts = OrganizeOptions(source: sb.url("src"),
                               renameRules: [RenameRule(find: "ad01@", replaceWith: "")])

    // 解析预览里真正声明「要做的事」的条目（表头「① 移动文件（→ …）」不含冒号，不会误计）
    let lines = try engine.plan(opts)
    let plannedActions = lines.filter {
        $0.contains("移动：") || $0.contains("重命名：") || $0.contains("删除空文件夹：")
    }.count
    let plannedSkips = lines.filter { $0.contains("跳过") }.count

    let result = try engine.run(opts)
    let actualActions = result.moved + result.renamed + result.deletedEmptyFolders

    check(plannedActions == actualActions,
          "预览声明 \(plannedActions) 条操作，实际执行 \(actualActions) 条（移动 \(result.moved) + 改名 \(result.renamed) + 删夹 \(result.deletedEmptyFolders)）")
    // 本场景有两个同名 same.mp4，其中一个必然冲突 → 预览与实际都必须是 1 条跳过
    check(plannedSkips == 1, "预览应声明 1 条跳过（同名冲突），实际 \(plannedSkips) 条")
    check(result.skipped.count == 1, "实际跳过应为 1 条，实际 \(result.skipped.count) 条：\(result.skipped)")
}

/// 同一批内改名撞车时，预览只能列一条，另一条应标为将跳过。
func test12b_rename_conflict_in_preview() throws {
    print("\n== 测试12b：同批改名冲突在预览中体现（D6） ==")
    let sb = Sandbox("d6b")
    defer { sb.cleanup() }

    sb.write("src/ad01@a.mp4", "1")
    sb.write("src/ad02@a.mp4", "2")

    let engine = quietEngine()
    // 引擎只做字面替换，不用正则：两条字面规则各管一个前缀
    let opts = OrganizeOptions(source: sb.url("src"), moveEnabled: false,
                               renameEnabled: true,
                               renameRules: [RenameRule(find: "ad01@", replaceWith: ""),
                                             RenameRule(find: "ad02@", replaceWith: "")],
                               deleteEmptyEnabled: false)

    let lines = try engine.plan(opts)
    let renameLines = lines.filter { $0.contains("重命名：") }
    let conflictLines = lines.filter { $0.contains("跳过") || $0.contains("冲突") }
    check(renameLines.count == 1,
          "预览只应列出 1 条真正会发生的改名，实际 \(renameLines.count) 条：\(renameLines)")
    check(conflictLines.count == 1,
          "另一条应标为「将跳过（重命名冲突）」，实际 \(conflictLines.count) 条")

    let result = try engine.run(opts)
    check(result.renamed == 1 && result.skipped.count == 1,
          "实际 renamed=1 / skipped=1，实际 \(result.renamed)/\(result.skipped.count)")
}

// MARK: - 测试13：大小写改名不留临时文件（D7）

/// 仅改大小写的两步改名成功后，不得残留 .__fileorganizer_tmp_* 临时文件。
func test13_case_only_rename_leaves_no_temp_residue() throws {
    print("\n== 测试13：大小写改名不留临时文件（D7） ==")
    let sb = Sandbox("d7")
    defer { sb.cleanup() }

    sb.write("src/abc.mp4", "1")

    var skipped: [String] = []
    let n = try quietEngine().renameFiles(in: sb.url("src"),
                                          rules: [RenameRule(find: "abc", replaceWith: "ABC")],
                                          includeExtensions: false, uppercase: false, skipped: &skipped)
    let names = sb.names("src")
    check(n == 1, "abc.mp4 → ABC.mp4 应改名 1 项，实际 \(n)")
    check(names.contains("ABC.mp4"), "结果名为 ABC.mp4，实际 \(names.sorted())")
    check(!names.contains { $0.hasPrefix(".__fileorganizer_tmp_") },
          "不得残留临时文件，实际 \(names.sorted())")
}

// MARK: - 测试14：符号链接语义（D8）

/// 指向目录的符号链接应按「链接本身」移动，且日志明确标注。
func test14_symlink_moved_as_link_not_followed() throws {
    print("\n== 测试14：符号链接按链接本身处理（D8） ==")
    let sb = Sandbox("d8")
    defer { sb.cleanup() }

    sb.write("outside/o.txt", "o")
    sb.write("src/real/in.mp4", "i")
    sb.symlink("src/链接", to: sb.url("outside"))

    let capture = LogCapture()
    let engine = capture.engine()
    let result = try engine.run(OrganizeOptions(
        source: sb.url("src"), moveDestination: sb.url("dest"),
        renameEnabled: false, deleteEmptyEnabled: false
    ))

    check(result.moved == 2, "in.mp4 与链接各 1 项，实际 \(result.moved)")
    check(sb.exists("dest/链接"), "链接本身被搬到目标")
    check(sb.exists("outside/o.txt"), "链接指向的内容不应被移动（不跟随）")
    check(capture.contains("符号链接"), "日志应明确标注这是符号链接，实际日志：\n\(capture.text)")
}

/// 只含「真实隐藏文件」的文件夹：预览与执行必须一致地判为不删（D6 第二处）。
func test12c_hidden_file_folder_consistency() throws {
    print("\n== 测试12c：含真实隐藏文件的文件夹，预览与执行一致（D6） ==")
    let sb = Sandbox("d6c")
    defer { sb.cleanup() }

    sb.write("src/只有真实隐藏文件/.secret.txt", "s")
    sb.write("src/只有系统垃圾/.DS_Store", "j")
    sb.write("src/有真文件/a.mp4", "a")

    let engine = quietEngine()
    let opts = OrganizeOptions(source: sb.url("src"),
                               moveEnabled: false,
                               renameEnabled: false,
                               deleteEmptyEnabled: true)
    let lines = try engine.plan(opts)
    let text = lines.joined(separator: "\n")

    check(!text.contains("只有真实隐藏文件"),
          "预览不得声称会删除「只有真实隐藏文件」的文件夹，实际输出：\(lines)")

    let result = try engine.run(opts)
    check(sb.exists("src/只有真实隐藏文件"),
          "含真实隐藏文件的文件夹必须保留（deleted=\(result.deletedEmptyFolders)）")
    check(!sb.exists("src/只有系统垃圾"), "只含 .DS_Store 的文件夹应被删除")
    check(sb.exists("src/有真文件"), "含真实文件的文件夹必须保留（本场景未开移动）")
}

/// 目标文件夹位于源内部、且事先已存在时，绝不能把自己列为待移动项。
/// 根因：`contentsOfDirectory` 返回的目录 URL 末尾带斜杠（`file:///…/out/`），
/// `URL(fileURLWithPath:)` 造的不带（`file:///…/out`），`URL ==` 比 absoluteString 会判为不等。
func test14b_destination_inside_source_is_never_moved_into_itself() throws {
    print("\n== 测试14b：目标文件夹在源内部时，不得把目标自己列为待移动项（D3/D5 回归） ==")
    let sb = Sandbox("d14b")
    defer { sb.cleanup() }

    sb.write("src/a.mp4", "a")
    sb.mkdir("src/out")

    // 关键：目标 URL 必须构造成「不带末尾斜杠」的形态（hasDirectoryPath == false），
    // 这才是真实 app 里 URL(fileURLWithPath: destinationPath) 的默认形态。
    // 而 contentsOfDirectory 返回的目录 URL 带末尾斜杠（hasDirectoryPath == true），
    // 两者 URL == 比较不相等 —— 用带斜杠的 URL（如 sb.url("src/out")）当夹具会掩盖这个 bug，
    // 老代码跑同一夹具也会通过，测试就失去了「红→绿」的判别力。
    let destPath = sb.url("src/out").path
    let dest = URL(fileURLWithPath: destPath, isDirectory: false)
    check(!dest.absoluteString.hasSuffix("/"),
          "夹具自检：目标 URL 不应带末尾斜杠，实际 \(dest.absoluteString)")

    let capture = LogCapture()
    let engine = capture.engine()
    let opts = OrganizeOptions(
        source: sb.url("src"), moveDestination: dest,
        moveFoldersToo: true, renameEnabled: false, deleteEmptyEnabled: false
    )

    let plan = try engine.prepareMoves(opts, landing: dest)
    check(plan.perform.count == 1 && plan.perform[0].from.lastPathComponent == "a.mp4",
          "计划里只能有 a.mp4，实际 \(plan.perform.map { $0.from.lastPathComponent })")
    check(plan.skipped.isEmpty, "不应有任何跳过，实际 \(plan.skipped)")

    let result = try engine.run(opts)
    check(result.moved == 1, "只应移动 a.mp4，实际 \(result.moved)")
    check(result.skipped.isEmpty, "不应产生「移动失败：out」，实际 \(result.skipped)")
    check(!capture.contains("移动失败"), "日志不应出现移动失败，实际：\n\(capture.text)")
}

// MARK: - 测试15：阶段 2 不变量（预览 == 执行）

/// 阶段 2 的验收不变量：预览声明的每一条操作与每一条跳过，执行时都必须恰好兑现一次。
func test15_plan_invariant_across_scenarios() throws {
    print("\n== 测试15：计划条目数 == 执行账目（阶段 2 不变量） ==")

    struct Scenario {
        let name: String
        let build: (Sandbox) -> OrganizeOptions
    }

    let scenarios: [Scenario] = [
        Scenario(name: "源=目标：深层文件搬出 + 改名 + 空夹") { sb in
            sb.write("src/子/ad01@a.mp4", "1")
            sb.write("src/子/deep/x.txt", "x")
            sb.write("src/空夹/.DS_Store", "j")
            return OrganizeOptions(source: sb.url("src"),
                                   renameRules: [RenameRule(find: "ad01@", replaceWith: "")])
        },
        Scenario(name: "自定义目标 + 同时移动文件夹") { sb in
            sb.write("src/A/a.mp4", "1")
            sb.write("src/B/b.mp4", "2")
            sb.mkdir("dest")
            return OrganizeOptions(source: sb.url("src"), moveDestination: sb.url("dest"),
                                   moveFoldersToo: true, renameEnabled: false)
        },
        Scenario(name: "移动冲突 + 改名冲突") { sb in
            sb.write("src/1/same.mp4", "1")
            sb.write("src/2/same.mp4", "2")
            sb.write("src/3/ad01@x.mp4", "3")
            sb.write("src/4/ad02@x.mp4", "4")
            sb.mkdir("dest")
            return OrganizeOptions(source: sb.url("src"), moveDestination: sb.url("dest"),
                                   renameRules: [RenameRule(find: "ad01@", replaceWith: ""),
                                                 RenameRule(find: "ad02@", replaceWith: "")])
        },
    ]

    for (i, sc) in scenarios.enumerated() {
        let sb = Sandbox("p15-\(i)")
        defer { sb.cleanup() }
        let opts = sc.build(sb)
        let capture = LogCapture()
        let engine = capture.engine()

        let lines = try engine.plan(opts)
        let plannedActions = lines.filter {
            $0.contains("移动：") || $0.contains("重命名：") || $0.contains("删除空文件夹：")
        }.count
        let plannedSkips = lines.filter { $0.contains("跳过") }.count
        let plan = try engine.makePlan(opts)
        let result = try engine.run(opts)
        let actual = result.moved + result.renamed + result.deletedEmptyFolders

        check(plannedActions == actual,
              "\(sc.name)：预览声明 \(plannedActions) 条，实际执行 \(actual) 条（移动 \(result.moved) + 改名 \(result.renamed) + 删夹 \(result.deletedEmptyFolders)）")
        check(plannedSkips == result.skipped.count,
              "\(sc.name)：预览声明 \(plannedSkips) 条跳过，实际 \(result.skipped.count) 条：\(result.skipped)")
        check(plan.count == actual,
              "\(sc.name)：makePlan 产出 \(plan.count) 个操作，实际执行 \(actual) 个")
        check(plan.skipped.count == result.skipped.count,
              "\(sc.name)：makePlan 跳过 \(plan.skipped.count) 个，实际 \(result.skipped.count) 个")

        // 日志里的「共 N 个文件」必须与预览一致：执行时磁盘已经变了，
        // 若重新扫一遍就会算出另一个数（这正是阶段 2 踩到过的坑）。
        if let planCount = scopeCount(lines.joined(separator: "\n")) {
            check(scopeCount(capture.text) == planCount,
                  "\(sc.name)：预览说重命名范围 \(planCount) 个文件，日志却说 \(String(describing: scopeCount(capture.text))) 个")
        }
    }
}

/// 从「共 N 个文件」里取出 N。
private func scopeCount(_ text: String) -> Int? {
    guard let head = text.range(of: "共 "),
          let tail = text.range(of: " 个文件", range: head.upperBound..<text.endIndex) else { return nil }
    return Int(text[head.upperBound..<tail.lowerBound])
}

// MARK: - 测试16：重命名看到「移动之后」的状态（阶段 2 核心收益）

/// 搬进目标之后才撞名的重命名，必须在**预览阶段**就被发现。
func test16_rename_conflict_visible_after_move() throws {
    print("\n== 测试16：预览能发现「搬完才撞名」的重命名冲突 ==")
    let sb = Sandbox("p16")
    defer { sb.cleanup() }

    // x/ad01@a.mp4 会改名成 a.mp4；y/a.mp4 会被原样搬进目标 —— 搬完正好撞名
    sb.write("src/x/ad01@a.mp4", "1")
    sb.write("src/y/a.mp4", "2")
    sb.mkdir("dest")

    let engine = quietEngine()
    let opts = OrganizeOptions(source: sb.url("src"), moveDestination: sb.url("dest"),
                               renameRules: [RenameRule(find: "ad01@", replaceWith: "")],
                               deleteEmptyEnabled: false)

    let lines = try engine.plan(opts)
    let text = lines.joined(separator: "\n")
    check(text.contains("重命名冲突"), "预览应提前指出改名会撞名，实际：\n\(text)")

    // 夹具自检：如果重命名直接读磁盘（不叠加移动结果），就看不到这个冲突——
    // 这正是阶段 2 之前的行为。两条自检保证本测试真的有判别力，而不是又一次「假通过」。
    let scanner = FileTreeScanner()
    let landing = sb.url("dest")
    let moveOps = try MoveStep(scanner: scanner).plan(opts, landing: landing).ops
    let targets = RenameStep(scanner: scanner).targets(opts, landing: landing, moveOps: moveOps)
    let naive = RenameStep(scanner: scanner).planForFiles(
        targets, rules: opts.renameRules, includeExtensions: false, uppercase: false,
        fs: VirtualFS(scanner: scanner))
    check(naive.skipped.isEmpty,
          "夹具自检：不叠加移动结果时应看不到冲突，实际 \(naive.skipped)")

    var fs = VirtualFS(scanner: scanner)
    fs.apply(moveOps)
    let aware = RenameStep(scanner: scanner).planForFiles(
        targets, rules: opts.renameRules, includeExtensions: false, uppercase: false, fs: fs)
    check(aware.skipped.count == 1,
          "叠加移动结果后应看到 1 条冲突，实际 \(aware.skipped)")

    let result = try engine.run(opts)
    check(result.moved == 2, "两个文件都应移动成功，实际 \(result.moved)")
    check(result.renamed == 0, "改名应因撞名被跳过，实际 renamed=\(result.renamed)")
    check(result.skipped.contains { $0.contains("重命名冲突") },
          "跳过原因应说明是重命名冲突，实际 \(result.skipped)")
    check(sb.names("dest").contains("ad01@a.mp4"), "冲突时保留原名，实际 \(sb.names("dest").sorted())")
    check(sb.names("dest").contains("a.mp4"), "目标原有 a.mp4 必须完好，实际 \(sb.names("dest").sorted())")
}

// MARK: - 测试17：重命名计算与校验是纯函数

/// `RenameCalculator` 不碰文件系统，可以直接单测规则链、扩展名开关与合法性校验。
func test17_rename_calculator_rules() throws {
    print("\n== 测试17：重命名计算与校验（纯函数） ==")

    func isFailure(_ r: Result<String, RenameIssue>) -> Bool {
        if case .failure = r { return true }
        return false
    }
    func isSuccess(_ r: Result<String, RenameIssue>) -> Bool {
        if case .success = r { return true }
        return false
    }

    // 规则链式应用：a1 → b1 → c1
    let chained = [RenameRule(find: "a1", replaceWith: "b1"),
                   RenameRule(find: "b1", replaceWith: "c1")]
    check(RenameCalculator.renamedName("a1.mp4", rules: chained,
                                       includeExtensions: false, uppercase: false) == "c1.mp4",
          "规则链式应用：a1.mp4 → c1.mp4")

    // 扩展名开关
    let extRule = [RenameRule(find: "MP4", replaceWith: "MOV")]
    check(RenameCalculator.renamedName("x.mp4", rules: extRule,
                                       includeExtensions: false, uppercase: false) == "x.mp4",
          "不开扩展名时规则不作用于扩展名")
    check(RenameCalculator.renamedName("x.MP4", rules: extRule,
                                       includeExtensions: true, uppercase: false) == "x.MOV",
          "开扩展名后规则命中扩展名")

    // 大写只作用于主干
    check(RenameCalculator.renamedName("abc.Mov", rules: [],
                                       includeExtensions: false, uppercase: true) == "ABC.Mov",
          "大写只改主干，扩展名保持原样")

    // 合法性校验
    check(isFailure(RenameCalculator.validate("", from: "a.mp4")), "空名应判非法")
    check(isFailure(RenameCalculator.validate(".mp4", from: "a.mp4")), "会变成隐藏文件，应判非法")
    check(isFailure(RenameCalculator.validate("a/b.mp4", from: "a.mp4")), "含 / 应判非法")
    check(isFailure(RenameCalculator.validate("..", from: "a.mp4")), ".. 是保留名")
    check(isFailure(RenameCalculator.validate(String(repeating: "x", count: 300), from: "a.mp4")),
          "超过 255 字节应判非法")
    check(isSuccess(RenameCalculator.validate(".hidden", from: ".hidden")),
          "本来就是隐藏文件，改名后仍是隐藏文件 → 合法")
}

// MARK: - 测试18：事件流接口（D9）

/// `OrganizerEngine.stream` 应把日志、结果按顺序交回，且 finished 必须是最后一个事件。
func test18_stream_reports_progress_and_result() throws {
    print("\n== 测试18：事件流接口（D9） ==")
    let sb = Sandbox("p18")
    defer { sb.cleanup() }

    sb.write("src/a.mp4", "a")
    sb.write("src/b.mp4", "b")
    sb.mkdir("dest")

    let opts = OrganizeOptions(source: sb.url("src"), moveDestination: sb.url("dest"),
                               renameEnabled: false, deleteEmptyEnabled: false)
    let collector = EventCollector()
    let done = DispatchSemaphore(value: 0)

    Task.detached {
        do {
            for try await event in OrganizerEngine.stream(opts, dryRun: false) {
                collector.append(event)
            }
        } catch {
            collector.append(.log("ERROR: \(error.localizedDescription)"))
        }
        done.signal()
    }

    check(done.wait(timeout: .now() + 10) == .success, "事件流应在 10 秒内结束")

    let events = collector.events
    let logs = events.compactMap { event -> String? in
        if case .log(let line) = event { return line }
        return nil
    }
    let finished = events.compactMap { event -> OrganizeResult? in
        if case .finished(let result) = event { return result }
        return nil
    }

    check(logs.contains { $0.contains("步骤① 移动文件") }, "应收到步骤① 的日志，实际 \(logs)")
    check(finished.count == 1, "应恰好收到 1 个 finished 事件，实际 \(finished.count)")
    check(finished.first?.moved == 2, "结果应为移动 2 项，实际 \(String(describing: finished.first?.moved))")
    if case .finished = events.last {
        check(true, "finished 是最后一个事件")
    } else {
        check(false, "finished 必须是最后一个事件，实际最后一个是 \(String(describing: events.last))")
    }
    check(sb.names("dest").contains("a.mp4") && sb.names("dest").contains("b.mp4"),
          "两个文件都应搬进目标，实际 \(sb.names("dest").sorted())")

    // 预览路径（UI 的「预览」按钮走的就是 dryRun=true）
    let dry = Sandbox("p18b")
    defer { dry.cleanup() }
    dry.write("src/c.mp4", "c")
    dry.mkdir("dest")
    let dryOpts = OrganizeOptions(source: dry.url("src"), moveDestination: dry.url("dest"),
                                  renameEnabled: false, deleteEmptyEnabled: false)
    let dryCollector = EventCollector()
    let dryDone = DispatchSemaphore(value: 0)
    Task.detached {
        do {
            for try await event in OrganizerEngine.stream(dryOpts, dryRun: true) {
                dryCollector.append(event)
            }
        } catch {
            dryCollector.append(.log("ERROR: \(error.localizedDescription)"))
        }
        dryDone.signal()
    }
    check(dryDone.wait(timeout: .now() + 10) == .success, "预览事件流应在 10 秒内结束")

    let dryEvents = dryCollector.events
    let preview = dryEvents.compactMap { event -> [String]? in
        if case .preview(let lines) = event { return lines }
        return nil
    }
    let dryFinished = dryEvents.filter { event in
        if case .finished = event { return true }
        return false
    }
    check(preview.count == 1, "预览应恰好产生 1 个 preview 事件，实际 \(preview.count)")
    check(preview.first?.contains { $0.contains("移动：") } == true,
          "预览条目应包含移动操作，实际 \(preview.first ?? [])")
    check(dryFinished.isEmpty, "预览不应产生 finished 事件")
    check(dry.exists("src/c.mp4"), "预览不得改动任何文件")
}

// MARK: - 阶段 3：交互与安全（D10）

/// 「停止」按钮的引擎侧：取消信号置位后，一个文件都不该再动。
func test19_cancellation_stops_before_touching_files() throws {
    print("\n▶ test19 停止信号")

    // (a) 开始前就取消：三个步骤都不该执行。
    do {
        let sb = Sandbox("p19a")
        defer { sb.cleanup() }
        sb.write("src/a.mp4")
        sb.write("src/b.mp4")
        sb.mkdir("src/空夹")

        let token = CancellationToken()
        token.cancel()
        let engine = OrganizerEngine(log: { _ in },
                                     isCancelled: { token.isCancelled },
                                     trashDeletions: false)
        let result = try engine.run(OrganizeOptions(source: sb.url("src")))

        check(result.cancelled, "取消后 result.cancelled 应为 true")
        check(result.moved == 0 && result.renamed == 0 && result.deletedEmptyFolders == 0,
              "取消后不应执行任何操作，实际 移动\(result.moved)/改名\(result.renamed)/删夹\(result.deletedEmptyFolders)")
        check(sb.exists("src/a.mp4") && sb.exists("src/b.mp4"), "取消后文件仍在原处")
        check(sb.exists("src/空夹"), "取消后空文件夹仍在（步骤③也不该跑）")
        check(result.summary.hasPrefix("已停止"),
              "summary 应说明是「已停止」而不是「完成」，实际「\(result.summary)」")
    }

    // (b) 执行到一半取消：正好做完 3 个操作，剩下的一个都不动。
    do {
        let sb = Sandbox("p19b")
        defer { sb.cleanup() }
        for i in 1...5 { sb.write("src/子/f\(i).mp4") }
        sb.mkdir("src/空夹")

        let counter = Counter()
        let engine = OrganizerEngine(log: { _ in },
                                     isCancelled: { counter.bump() > 3 },
                                     trashDeletions: false)
        let result = try engine.run(OrganizeOptions(source: sb.url("src")))

        check(result.cancelled, "第 4 个操作前停止：cancelled 应为 true")
        check(result.moved == 3, "应正好完成 3 次移动，实际 \(result.moved)")
        check(entries(sb.url("src")).filter { $0.hasSuffix(".mp4") }.count == 3,
              "源根目录应有 3 个文件，实际 \(entries(sb.url("src")))")
        check(entries(sb.url("src/子")).count == 2,
              "未搬完的 2 个文件应留在原子文件夹，实际 \(entries(sb.url("src/子")))")
        check(sb.exists("src/空夹"), "停止后不应再执行步骤③")
        check(result.deletedEmptyFolders == 0, "停止后不应删除任何空文件夹，实际 \(result.deletedEmptyFolders)")
    }
}

/// 删除空文件夹：开启时走废纸篓，关闭时直接删。两种模式都必须如实汇报。
func test20_delete_uses_trash_when_enabled() throws {
    print("\n▶ test20 删除走废纸篓")

    // (a) 开启废纸篓：路由必须是 trashItem，而不是悄悄直接删。
    do {
        let sb = Sandbox("p20a")
        defer { sb.cleanup() }
        sb.mkdir("src/空夹")

        let log = LogCapture()
        let engine = log.engine(trash: true)
        let result = try engine.run(OrganizeOptions(source: sb.url("src"),
                                                    moveEnabled: false, renameEnabled: false))

        check(log.contains("移到废纸篓"), "开启后日志应写「移到废纸篓」，实际：\n\(log.text)")
        check(!log.contains("· 删除空文件夹"), "开启后不应出现直接删除的日志")

        if result.trashed.isEmpty {
            // 无用户会话 / 无废纸篓权限的环境会走到这里（headless 测试进程即是）。
            // 此时正确的行为是明确报告失败并保留文件夹，而不是退化成直接删。
            check(result.skipped.contains { $0.contains("移到废纸篓失败") },
                  "废纸篓不可用时必须报告失败，实际跳过 \(result.skipped)")
            check(sb.exists("src/空夹"), "废纸篓不可用时空文件夹应原样保留")
            check(result.deletedEmptyFolders == 0,
                  "未真正移入废纸篓时不应计入删除数，实际 \(result.deletedEmptyFolders)")
        } else {
            check(!sb.exists("src/空夹"), "移入废纸篓后源位置不应再有该文件夹")
            check(result.deletedEmptyFolders == 1, "应计入 1 个删除，实际 \(result.deletedEmptyFolders)")
            let trashed = result.trashed[0]
            check(FileManager.default.fileExists(atPath: trashed.path),
                  "废纸篓里应能找到它：\(trashed.path)")
            try? FileManager.default.removeItem(at: trashed)   // 别给用户留垃圾
        }
    }

    // (b) 关闭废纸篓：直接删除，日志也要说清楚是「删除」。
    do {
        let sb = Sandbox("p20b")
        defer { sb.cleanup() }
        sb.mkdir("src/空夹")

        let log = LogCapture()
        let engine = log.engine(trash: false)
        let result = try engine.run(OrganizeOptions(source: sb.url("src"),
                                                    moveEnabled: false, renameEnabled: false))

        check(!sb.exists("src/空夹"), "关闭废纸篓后空文件夹应被直接删除")
        check(result.deletedEmptyFolders == 1, "应计入 1 个删除，实际 \(result.deletedEmptyFolders)")
        check(result.trashed.isEmpty, "直接删除不应记录废纸篓路径")
        check(log.contains("· 删除空文件夹"), "日志应写「删除空文件夹」，实际：\n\(log.text)")
    }
}

/// 执行前确认框的文案：数字必须与真正要执行的操作一一对应。
func test21_confirmation_text_matches_plan() throws {
    print("\n▶ test21 执行前确认文案")

    let sb = Sandbox("p21")
    defer { sb.cleanup() }
    sb.write("src/甲/same.mp4")
    sb.write("src/乙/same.mp4")
    sb.write("src/乙/keep.mp4")
    sb.mkdir("src/空夹")

    let engine = quietEngine()
    let plan = try engine.makePlan(OrganizeOptions(source: sb.url("src"), renameEnabled: false))
    let text = plan.confirmationText

    check(plan.moveCount == 2, "应计划移动 2 项（同名冲突的另一个改为跳过），实际 \(plan.moveCount)")
    check(plan.renameCount == 0, "未开重命名时不应有改名操作")
    check(plan.removeCount == 2,
          "应计划删除 2 个空文件夹（空夹 + 被搬空的「甲」），实际 \(plan.removeCount)")
    check(plan.skipped.count == 1, "同名冲突应计入 1 条跳过，实际 \(plan.skipped)")
    check(plan.moveCount + plan.renameCount + plan.removeCount == plan.count,
          "三个计数之和必须等于计划总数，否则确认框会漏报")
    check(text.hasPrefix("将"), "确认文案应以「将」开头，实际「\(text)」")
    check(text.contains("移动 2 项"), "确认文案应含「移动 2 项」，实际「\(text)」")
    check(text.contains("删除 2 个空文件夹"), "确认文案应含「删除 2 个空文件夹」，实际「\(text)」")
    check(text.contains("跳过 1 项"), "确认文案应含「跳过 1 项」，实际「\(text)」")

    // 空计划给的是「没有需要整理的项目」，而不是一句残缺的「将。」
    let empty = try engine.makePlan(OrganizeOptions(source: sb.url("src"),
                                                    moveEnabled: false, renameEnabled: false,
                                                    deleteEmptyEnabled: false))
    check(empty.confirmationText == "没有需要整理的项目。",
          "空计划的文案应为「没有需要整理的项目。」，实际「\(empty.confirmationText)」")
}

func main() {
    do {
        try test1_default_no_preset_rules()
        try test2_custom_rules_rename()
        try test3_custom_destination()
        try test4_plan_dry_run()
        try test5_delete_empty_behaviors()
        try test6_rename_uppercase()
        try test7_rename_scope_excludes_preexisting_destination_files()
        try test7b_same_root_renames_files_already_at_root()
        try test8_destination_folder_is_never_deleted()
        try test8b_rejects_destination_above_source()
        try test9_move_folders_too_same_root_is_explicit_noop()
        try test9b_move_folders_too_custom_dest_moves_folders()
        try test10_rename_result_validation()
        try test11_move_conflicts_are_reported()
        try test12_plan_matches_execution()
        try test12b_rename_conflict_in_preview()
        try test12c_hidden_file_folder_consistency()
        try test13_case_only_rename_leaves_no_temp_residue()
        try test14_symlink_moved_as_link_not_followed()
        try test14b_destination_inside_source_is_never_moved_into_itself()
        try test15_plan_invariant_across_scenarios()
        try test16_rename_conflict_visible_after_move()
        try test17_rename_calculator_rules()
        try test18_stream_reports_progress_and_result()
        try test19_cancellation_stops_before_touching_files()
        try test20_delete_uses_trash_when_enabled()
        try test21_confirmation_text_matches_plan()
    } catch {
        print("测试抛出异常：\(error)")
        failed += 1
    }
    print("\n========================================")
    if failed == 0 {
        print("全部自测通过 ✔")
        exit(0)
    } else {
        print("有 \(failed) 项断言失败 ✘")
        exit(1)
    }
}

main()