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
    let engine = OrganizerEngine(log: { print("    \($0)") })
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
    let engine = OrganizerEngine()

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

    let engine = OrganizerEngine()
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

    let engine = OrganizerEngine()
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
    let engine = OrganizerEngine(log: { print("    \($0)") })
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
    let engine = OrganizerEngine()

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

func main() {
    do {
        try test1_default_no_preset_rules()
        try test2_custom_rules_rename()
        try test3_custom_destination()
        try test4_plan_dry_run()
        try test5_delete_empty_behaviors()
        try test6_rename_uppercase()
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