# 代码库体检账本

由 `audit-codebase` 维护。每轮体检先读它决定范围，跑完再更新。

## 模块表

| 模块 | 路径 | 源码行数 | 最近深审 | 深审时的提交 | 未结的严重问题 |
|------|------|---------|---------|-------------|---------------|
| MachOObjCSection | `Sources/MachOObjCSection/` | 10,503 | 2026-12-05 | `34d2380` | 3（1 待确认） |
| MachOObjCSectionC | `Sources/MachOObjCSectionC/` | 310（C） | 2026-12-05 | `34d2380` | 0 |
| ObjCCodeReferences | `Sources/ObjCCodeReferences/` | 1,202 | 2026-12-05 | `34d2380` | 1（待确认） |
| ObjCMetadataSource | `Sources/ObjCMetadataSource/` | 881 | 2026-12-05 | `34d2380` | 0 |
| ObjCDeclarationRendering | `Sources/ObjCDeclarationRendering/` | 1,804 | 2026-12-05 | `34d2380` | 0 |
| ObjCIndexing | `Sources/ObjCIndexing/` | 988 | 2026-12-05 | `34d2380` | 0 |
| ObjCInterface | `Sources/ObjCInterface/` | 2,044 | 2026-12-05 | `34d2380` | 0 |
| ObjCDiffing | `Sources/ObjCDiffing/` | 2,562 | 2026-12-05 | `34d2380` | 0 |
| ObjCOutputTransformer | `Sources/ObjCOutputTransformer/` | 336 | 2026-12-05 | `34d2380` | 0 |
| ObjCTypeIndexing | `Sources/ObjCTypeIndexing/` | 102 | 2026-12-05 | `34d2380` | 0 |
| objc-section | `Sources/objc-section/` | 1,309 | 从未 | — | — |
| Benchmarks | `Benchmarks/Benchmarks/`（独立的 SwiftPM 包） | 603 | 从未 | — | — |

- `objc-section` 按 [0010](../../Evolutions/0010-remove-objc-section-cli.md) 待删除，它的问题已裁决不修，轮转排在最后；删除后从表里移除。
- 测试 target（`Tests/`，约 10,400 行）不单独深审，只在机械扫描与排除死代码时使用。
- 「未结的严重问题」在修复后更新：2026-12-05 那轮的 #1–#7 已修（另修了修复时发现的多协议类型名问题），#13 已裁决不修，#11 于 2026-12-09 修掉；未结的是 #8、#9 与待确认的 #10、#12，见那轮报告末尾的「处理结果」。

**不审**：`Derived/`（Tuist 生成的 Info.plist 与 modulemap）、`.build/`、`Changelogs/`（发布说明）、`Documentations/`。

## 规则检查式

在仓库根运行。除特别注明外，都排除注释行：`| grep -vP '^\S+:\d+:\s*//' | wc -l`。

| 规则 | 来源 | 检查式 | 2026-12-05 |
|------|------|--------|-----------|
| 不用 `print` 打日志 | 全局指令「编码风格」 | `rg -nP '\bprint\(' Sources -g '*.swift'` | 5（都是 `objc-section` 的标准输出，不算日志） |
| 不手写 `os.Logger` / `OSSignposter` | 全局指令「编码风格」 | `rg -nP '\b(Logger\(\|OSSignposter\|os_log\(\|NSLog\()' Sources -g '*.swift'` | 0 |
| 泛型参数不用单字母或首字母 | 全局指令「编码风格」 | `rg -nP '\b(func\|struct\|class\|enum\|protocol\|typealias\|init\|subscript)\b.*<\s*[A-Z]{1,2}\s*[:,>]' Sources -g '*.swift'` | 3 |
| 局部变量不缩写（常见缩写名单） | 全局指令「编码风格」 | `rg -nP '\b(let\|var\|for)\s+\(?(i\|j\|k\|n\|idx\|tmp\|temp\|ptr\|buf\|len\|cnt\|str\|num\|obj\|ret\|res\|val\|arr\|dict\|ctx\|cfg\|err\|msg\|addr\|cls\|desc\|info)\b' Sources -g '*.swift'` | 82 |
| `ObjCCodeReferences` 不把地址变成指针 | `Internal/ObjCCodeReferences.md`「源码规则」 | `rg -nP 'Unsafe(Mutable)?(Raw)?Pointer(<[^>]*>)?\(bitPattern:' Sources/ObjCCodeReferences \| wc -l`（不排除注释） | 0 |
| `ObjCCodeReferences` 不写 `swift_` 字面量 | `Internal/ObjCCodeReferences.md`「源码规则」 | `rg -nP '"[^"]*swift_[^"]*"' Sources/ObjCCodeReferences \| grep -vP ':\s*//' \| wc -l` | 0 |
| 读可能是 bind 的槽位不先判 `isBind` | `Internal/SelfBindPointerSlots.md`「规则」 | `rg -n '\.isBind\b' Sources -g '*.swift' \| wc -l` | 0 |
| SwiftLint 告警总数 | `.swiftlint.yml` | `swiftlint lint --quiet --no-cache Sources 2>/dev/null \| wc -l` | 245 |

只保留最近 6 轮的计数列。规则改了就新增一行；旧行保留到计数归零或规则作废，作废时在「规则」栏注明。

## 运行记录

| 日期 | 分支 | 提交 | 范围 | 严重 bug | 结构类 | 报告 |
|------|------|------|------|---------|--------|------|
| 2026-12-05 | `next` | `34d2380` | 首轮：改动集 42 个源文件（自 `774b2ba`，近 30 天）+ 轮转除 `objc-section` 外全部 10 个模块 | 13（4 待确认） | 17 | [CodebaseAudit20261205.md](CodebaseAudit20261205.md) |
