# 0019 - 合并头文件里 struct 与 union 类型的 ivar 逐字段标注变化

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-12-06
- **最后更新**: 2026-12-07
- **所属愿景**: 无
- **关联提案**: [0015](0015-objc-evolution-interface.md)（合并头文件本身，本案改其中「modified 的两边」一条的适用面）、[0016](0016-objc-evolution-image-groups.md)（image 组，本案不改搬家的写法）
- **实现分支 / PR**: `feature/objc-evolution-ivar-field-annotations`（worktree `.worktrees/MachOObjCSection-EvolutionIvarFieldAnnotations`，从 `next` 切），2026-12-07 合入 `next`
- **配套文档**: 使用指南 [ObjCSectionCommandLine.md](../Guides/ObjCSectionCommandLine.md#库调用方把-n-个版本合并成一份带演进标注的头文件) 补一条；术语表 [evolution interface](../Glossary.md#evolution-interface演进合并头文件) 改一句
- **网页版**: 同目录同名的 `.html`

## 摘要

`ObjCEvolutionInterfaceBuilder` 合并出的头文件里，一个类型是内联展开的 struct 或 union 的 ivar（典型是 `struct { int _hidden : 1; … } _flags;` 这样的位域标志字）一旦变了，整个 struct 被压成一行，新旧两边并排写在 struct 第一行的注释里，往往几百上千个字符，看不出到底是哪一个位域变了。本案把变化下放到字段：每个字段按名字跨版本对应，字段自己有存在位图，新增、删除、修改各标在字段那一行，删掉的字段留在它最后出现的位置；struct 第一行只留 ivar 自己的位图、增删与搬迁，修改只写一个不带两边的 `modified in X`；struct 外壳（第一行与 `} _flags;`）变了的那一版，再写外壳的两边（`struct __aFlags { … } _aFlags; → struct { … } _aFlags;`），字段照常逐个比较。嵌套的、字段有名字的 struct 递归同样处理。某版不是展开的 struct，或者字段全都没有名字时，照旧整体标注。只改合并头文件的渲染，`ObjCAPIEvolution`、lineage 报告和 JSON 都不变。

## 动机

0015 定下「`modified` 的新旧两边是两个版本各自渲染出的那一行，多行的渲染（内联展开的匿名 struct）合成一行」。对方法和属性这没问题，对 struct ivar 就成了一面墙。实测 macOS 11.0 → 27.0 共 51 个版本的 AppKit image 组合并头文件（`~/Documents/SwiftInterfaceTests/macOS-27.0.0-AppKit+UIFoundation+CollectionViewCore+CoreAutoLayout-ObjCEvolutionInterface.h`）：

- struct / union 第一行带标注的 ivar 有 173 个，其中 129 个带 `modified`；这 129 个里 96 个含位域，57 个修改了不止一次。
- `NSApplication` 的 `struct __appFlags {…} _appFlags;` 一行注释里重复了 31 个位域两遍、每次修改再来两遍；读者只能把两边复制出来逐字段比对，才知道 12.0 加的是哪一位。
- 典型的一处（`_flags`，12.0 加了 `_wrappedByCluster`、`_reserved` 从 28 位缩到 27 位）现在写成：

  ```objc
  struct {  // [●●●…] modified in 12.0: struct { int _directionState : 2; int _drawsOutside : 1; int _standaloneAttachment : 1; int _reserved : 28; } _flags; → struct { int _directionState : 2; int _drawsOutside : 1; int _standaloneAttachment : 1; int _wrappedByCluster : 1; int _reserved : 27; } _flags;
      int _directionState : 2;
      …
  ```

不含位域的 33 个同样是这个问题，比如 `_engineVarTable` 在 14.0 只是嵌套的 `freeIndexes` 里多了一个 `_popCount`，注释却把整个 struct 写了两遍。

## 前期调研

- **合并头文件的三层**：`Sources/ObjCInterface/ObjCEvolutionInterfaceBuilder.swift` 逐版本渲染并记录每个成员的渲染（`recordMembers`，`:382`）；`Sources/ObjCInterface/Internal/ObjCEvolutionContainerLayout.swift` 的 `ObjCEvolutionContainerAssembler` 把一个容器排成行并挂标注——`memberLines`（`:353`）把成员渲染拆成行、标注只挂第 0 行，`annotation(of:subject:renderings:layout:)`（`:385`）把 `modified` 的两边写成 `ObjCEvolutionMarking.singleLine` 压成的一行；`Sources/ObjCInterface/Internal/ObjCEvolutionMarking.swift` 负责措辞、对齐与超宽换行。
- **渲染只存字符串**：`ObjCEvolutionContainerRenderings.record(_:for:at:)` 按渲染文本去重，只在和上一代不同时追加一代（`ObjCEvolutionRenderedGeneration`）；`rendering(of:atVersion:)` 取某版本的那一代。没有结构信息，所以字段级的比较要在记录时补上。
- **ivar 的比较单位是整个 ivar**：`ObjCMemberRecord.make(_ ivarInfo:)`（`Sources/ObjCDiffing/ObjCMemberRecord.swift:108`）以名字为 identity、类型编码为 payload，struct 里任何一位变了都是整个 ivar 的一次 `modified`。lineage 不知道字段，本案也不改它——字段级的事实只在渲染层用得到。
- **struct ivar 怎么渲染**：`ObjCIvarInfo.semanticString(using:)`（`Sources/ObjCDeclarationRendering/ObjCDump+SemanticString.swift:307`）对数组、指针、修饰符逐层展开到元素类型，`ObjCType.semanticDecoded(level: 1, context:)` 遇到 struct / union 时，在 `context.isExpandHandler(name, isStruct)` 为真时写 ` {`、`MemberList(level: 2)` 里每个字段一行（`ObjCField.semanticString(fallbackName: "x<i>", level: 2, context:)`，公开）、再 `Indent(level: 1)` + `}`。嵌套的 struct 字段同理，层级加一。合并头文件用的 `isExpandHandler`（`ObjCInterfaceBuilder.makeContext`，`Sources/ObjCInterface/ObjCInterfaceBuilder.swift:85`）：匿名的一律展开，有名字的只在本镜像没有它的独立定义时展开——所以同一个有名字的 struct 在不同版本可能一会儿展开、一会儿按名字引用，那就是外壳变了。
- **字段的名字**：`ObjCField.name` 是 `String?`。类型编码不带字段名时为 `nil`，渲染成位置名 `x0`、`x1`……；匿名的嵌套 union 名字是空串，渲染成 `} ;`。AppKit 那 129 个里有 7 个字段全无名字。
- **0015 的不变式**：归档 cache 测试 `everyChangedLineageHasOneAnnotation`（`Tests/ObjCInterfaceTests/ObjCEvolutionInterfaceArchivedCacheTests.swift`）断言「有变化的 lineage 数 == 头文件里的标注数」。本案让 struct 第一行保留不带两边的 `modified in X`，所以每条 lineage 仍恰好一条标注；字段标注是另加的，测试改为只数字段行以外的标注。
- **验证过什么**：实现前先用归档的 macOS 11.0.1 / 12.0.1 / 13.0 cache 跑出 AppKit 的三版合并头文件作基线，实现后再跑一份逐行对比（见落地步骤 3 的证据）。三版里带 `modified` 的 struct ivar 有 41 个。最初的实现要求外壳各版相同，7 个因此整体标注：5 个是 12.0.1 的类型编码去掉了 struct 标签名（`struct __aFlags {` → `struct {`）或数组维度变了（`_subsystemContexts[20]` → `[18]`），2 个字段全无名字。按 51 版文件里各次 `modified` 两边粗算，129 个里外壳变过的有 12 个，于是改为外壳变化也逐字段（见决策日志）；之后三版里只剩字段全无名字的 2 个整体标注，51 版粗算约 11 个。

## 提议方案

对每个 ivar，`ObjCEvolutionContainerRenderings` 在记录一代新渲染时，顺带把它切成「外壳 + 字段」：外壳是 struct 第一行（`struct {`、`const struct Foo {`）和最后一行（`} _flags;`、`} *_stack;`、`} _rowTables[2];`），中间按字段切成一段一段，每段记下字段的 key（有名字的用名字，没名字的用 `#<第几个无名字段>`）。切分靠逐个字段单独渲染、按行数对齐整体渲染的行，再核对每段第一行，对不上就放弃切分。

组装一个渲染在轴上变过的 ivar 时（不止一代渲染；不要求 lineage 里有 `modified`——ivar 删掉又加回、两次的字段不同时，lineage 只有 `removed` 与 `added`，字段的变化照样要标），如果它在场的每个版本都切得开，就走逐字段：

- **struct 第一行**：ivar 自己的位图；`added` / `removed` / `moved` 照旧；`modified` 只写 `modified in X`，不写两边——除非那一版的外壳与上一版不同，这时写外壳的两边，字段用省略号代替（`struct _sFlags { … } sFlags; → struct { … } sFlags;`）。所以每条 lineage 仍恰好一条标注。struct 的第一行与最后一行取最新一版的。
- **字段**：合并顺序取最新版本的顺序，删掉的字段插回它最后出现的位置（与成员的 `ObjCEvolutionMemberLayout.interleaving` 同一规则）。字段的位图 = 该版本 ivar 在场且有这个字段。事件只在 ivar 两次在场之间比较（中间缺席的版本跳过）：前无后有 `added`，前有后无 `removed`，文字不同 `modified`，两边是字段各自压成的一行（`int _reserved : 28; → int _reserved : 27;`）。ivar 本身加入或删掉时，字段不跟着重复标注——与「加入的容器只标容器那一行，成员不再各自标注」一致。没有事件的字段不标注。
- **嵌套**：字段本身是展开的 struct / union、在场的各版本都切得开，就递归：它的第一行挂自己的位图与 `modified`（外壳变了的那版写外壳两边，否则不写两边），里面的字段各自标注；否则整个嵌套字段当一个字段比较，两边压成一行。
- **字段行的缩进**：渲染里第 1 行起自带的空格换算成 `ObjCEvolutionLine.indentLevel`，所以超过列宽上限、换到下一行的字段标注落在比字段深一级的位置，和其他成员一样。

不满足条件的 ivar 照 0015 整体标注：某版不是展开的 struct（换成了别的类型、有名字的 struct 在某版按名字引用而不展开），或某一层的字段全无名字（`x0`……按位置命名，插一个字段后面全错位，不如整体比较诚实）。只是外壳变了——struct 名字去掉或改了、数组维度变了、struct 换成 union、加了指针——仍逐字段。

外壳变化只在 lineage 的 `modified` 事件上说明。ivar 删掉又加回、两次外壳不同时，lineage 只有 `removed` 与 `added`，struct 行不写外壳的变化，只显示最新一版的外壳；字段的变化照常标。

### 非目标

- 不改 `ObjCAPIEvolution`、`ObjCMemberLineage`、lineage 报告与 JSON：字段级的事实只存在于合并头文件。
- 不改 C struct / union 定义那一节（0015：取最新版本、不标注）。
- 不给 ivar 或字段写可用性宏（SDK 从不给 ivar 标）。
- 不改直接声明为位域的 ivar（`int _preventArchiving : 1;` 本来就是独立的 ivar，已经逐个标注）。
- 不处理字段全无名字的 struct 的按位置比较。

## 改动地图

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Sources/ObjCInterface/Internal/ObjCEvolutionFieldTracking.swift` · `ObjCEvolutionAggregateLines`、`ObjCEvolutionFieldLines` | 新增 | 一代 ivar 渲染切成外壳 + 字段段落的结构，及从 `ObjCIvarInfo` + 渲染上下文切分的工厂 | 字段级比较需要结构，渲染只存了字符串 | 1 |
| 同上 · `ObjCEvolutionFieldMerger`（暂名） | 新增 | 跨版本合并字段：顺序、位图、事件、嵌套递归，产出 `[ObjCEvolutionLine]` | 字段级的标注逻辑 | 2 |
| `Sources/ObjCInterface/Internal/ObjCEvolutionContainerLayout.swift` · `ObjCEvolutionRenderedGeneration` | 修改 | 多存一份可选的 `ObjCEvolutionAggregateLines` | 每一代的切分结果 | 1 |
| 同上 · `ObjCEvolutionContainerRenderings` | 修改 | 新增 `recordIvar(_:for:at:context:)`（只在追加新一代时切分）与 `generation(of:atVersion:)` | 记录与取用切分结果；测试也走这个入口 | 1 |
| 同上 · `ObjCEvolutionMemberLayout.interleaving` | 修改 | 泛化成 `<Key: Hashable>` | 字段顺序复用同一规则 | 2 |
| 同上 · `ObjCEvolutionContainerAssembler.memberLines`、`annotation(of:…)` | 修改 | 能逐字段时改走字段合并；struct 行的 `modified` 不写两边 | 接入 | 2 |
| `Sources/ObjCInterface/ObjCEvolutionInterfaceBuilder.swift` · `recordMembers` | 修改 | ivar 改调 `recordIvar` | 接入 | 1 |
| `Tests/ObjCInterfaceTests/ObjCEvolutionIvarFieldTests.swift` | 新增 | 手造类型编码跑通记录 → 演进 → 组装 → 成文，逐行断言 | 主要的行为测试，不依赖归档 cache | 1、2 |
| `Tests/ObjCInterfaceTests/ObjCEvolutionInterfaceArchivedCacheTests.swift` | 修改 | 计数测试只数字段行以外的标注；加一条真实 AppKit 位域字段的断言 | 0015 的不变式与真实数据 | 3 |
| `Documentations/Guides/ObjCSectionCommandLine.md` | 修改 | 合并头文件一节补「struct ivar 逐字段标注」一条 | 调用方看不出来的契约 | 4 |
| `Documentations/Glossary.md` · evolution interface | 修改 | 「每条注释都是一条 lineage」改为字段标注例外 | 术语定义要准 | 4 |
| `Documentations/Evolutions/0015-objc-evolution-interface.md` | 不改 | 已落地的提案保持原貌，本案在关联提案里指回它 | 提案是决策快照 | — |
| `Documentations/Evolutions/README.md`、`Documentations/README.md` | 修改 | 登记本案 | 索引 | 0 |

## 架构图

改了什么：

```text
ObjCEvolutionInterfaceBuilder.render(...)
└── recordMembers(ivars:…)
    ~   renderings.record(rendering, for:, at:)            (ivars)
    +   renderings.recordIvar(ivarInfo, for:, at:, context:)
            └── + ObjCEvolutionAggregateLines.make(rendering:, type:, context:)   (only when a new generation is appended)

ObjCEvolutionRenderedGeneration
    firstVersionIndex, rendering
  + aggregate: ObjCEvolutionAggregateLines?
        openingLine ─ fields: [ObjCEvolutionFieldLines] ─ closingLine
                              key, lines, aggregate? (nested)

ObjCEvolutionContainerAssembler.lines(forContainer:…)
└── memberLines(memberKey, lineage, …)
    + if every present generation splits:
    +     ObjCEvolutionFieldMerger.lines(aggregatesByVersion:, memberAnnotation:, indentLevel:)
    +         ├── struct line   ← ivar annotation, `modified` without sides, or with the two shells
    +         ├── field lines   ← per-field presence + added / removed / modified(old → new)
    +         │     └── nested struct with named fields → recurse
    +         └── closing line
      else: whole-ivar annotation, as 0015 (unchanged)
```

数据流（一个 ivar）：

```text
version v ──render──> SemanticString ──split──> AggregateLines? ──┐
                                                                  ├─> per version: aggregate | nil (ivar absent)
lineage.presence (ObjCAPIEvolution) ─────────────────────────────┘
        └─> FieldMerger: merged keys (newest order + interleaving)
                       per key: presence[v], events between consecutive present versions
                       └─> [ObjCEvolutionLine] ──> ObjCEvolutionMarking.renderBlock (unchanged)
```

## 详细设计

新文件 `Sources/ObjCInterface/Internal/ObjCEvolutionFieldTracking.swift`（全部 `internal`）：

```swift
/// An expanded struct or union of one ivar rendering, split at its fields.
struct ObjCEvolutionAggregateLines: Sendable {
    /// `struct {`, `const struct Name {` — the aggregate's first line.
    let openingLine: SemanticString
    let fields: [ObjCEvolutionFieldLines]
    /// `} _flags;`, `} *_stack;`, `} _rowTables[2];` — its last line.
    let closingLine: SemanticString

    /// Whether `other` has the same opening and closing text.
    func hasSameShell(as other: ObjCEvolutionAggregateLines) -> Bool

    /// `struct __flags { … } _flags;` — one side of a change to the shell.
    var shellText: String

    /// The opening line's change from `older` to `newer`: the two shells when
    /// they differ, else `modified` without sides.
    static func openingChange(from older: ObjCEvolutionAggregateLines, to newer: ObjCEvolutionAggregateLines) -> ObjCEvolutionAnnotation.Event.Change

    /// `rendering` split at the fields of the struct or union `type` leads
    /// to (through arrays, pointers and modifiers), or `nil` when the
    /// rendering does not expand it, a level names no field, two fields share
    /// a name, or the field renderings do not line up with `rendering`.
    static func make<MachO: ObjCMetadataSource>(
        rendering: SemanticString,
        type: ObjCType?,
        context: ObjCRenderingContext<MachO>
    ) -> ObjCEvolutionAggregateLines?
}

/// One field of an ``ObjCEvolutionAggregateLines``.
struct ObjCEvolutionFieldLines: Sendable {
    /// The field's name; `#0`, `#1`, … for the unnamed fields in order.
    let key: String
    /// The field's lines as the whole rendering holds them, indentation included.
    let lines: [SemanticString]
    /// Set when the field is itself an expanded struct or union that splits.
    let aggregate: ObjCEvolutionAggregateLines?
}
```

切分：`lines = ObjCEvolutionMarking.lines(of: rendering)`，少于 3 行即不展开。逐个字段 `field.semanticString(fallbackName: "x\(index)", level: level + 1, context:)` 单独渲染得到行数，`1 + Σ行数 + 1 == lines.count` 才切；每段第一行去掉前导空格后须与单独渲染的第一行相同。字段的类型经数组、指针、修饰符剥到 struct / union 且该段多于 1 行时，递归切分（`level + 1`）。一层里没有任何有名字的字段，或有名字的字段重名，这一层不切（嵌套层不切时，字段仍作为整体参与外层比较）。

记录：`ObjCEvolutionContainerRenderings.recordIvar(_ ivarInfo: ObjCIvarInfo, for memberKey: ObjCAPIKey, at versionIndex: Int, context:)` 渲染 ivar；与最新一代文字相同就返回，否则切分后追加一代。切分只在追加时做一次，一个 ivar 至多做「渲染变化次数」次。

组装：`memberLines` 先看成员有没有不止一代渲染（`generationCount(of:) > 1`）；有，就对每个在场的版本取那一代（`generation(of:atVersion:)`），全部切得开，才交给字段合并（`fieldTrackedLines`）；ivar 自己的标注在那里生成：`added` / `removed` / 搬迁照旧，`modified` 用 `openingChange(from:to:)` 比较事件版本与前一版的切分结果。方法与属性的每一代都没有切分结果，在第一个在场版本就退回原路径。字段合并（递归函数，输入是每版本的 `ObjCEvolutionAggregateLines?`，`nil` 表示外层缺席）：

1. 合并 key：从最新版本往前，`ObjCEvolutionMemberLayout.interleaving(order, into: merged)`。
2. 每个 key：`fieldsByVersion[v]`；位图 `presence[v] = fieldsByVersion[v] != nil`。
3. 事件：`previous` 是上一个外层在场的版本；外层在场的版本 `v` 与 `previous` 比较，`nil → 有` 为 `added`、`有 → nil` 为 `removed`、行文字不同为 `modified`。
4. 嵌套：该字段每个在场版本都有 `aggregate` → 递归，字段第一行的 `modified` 由 `openingChange(from:to:)` 决定（外壳变了写外壳两边，否则不写两边）；否则 `modified` 两边是 `ObjCEvolutionMarking.singleLine(text:)` 压成的字段文字。
4a. 第一行与最后一行取最新在场版本的那一份；外壳不同的版本只在第一行的 `modified` 里出现。
5. 字段内容取最新在场版本的那一段；行首空格按 `ObjCEvolutionMarking.indentWidth` 换算成 `indentLevel`（`ObjCEvolutionFieldMerging.indentedLine`，除不尽就保留原样、`indentLevel` 为 0）。

字段标注让声明块里带标注的行变长，块内统一的对齐列会跟着右移（上限仍是 72 列），同一个类里其他成员的标注也一起移过去；只是空格数变了。

`ObjCEvolutionMarking` 与 `renderBlock` 不改：对齐按整个声明块里最长的带标注行，字段行自然参与。

## 替代方案考量

- **struct 第一行完全不写 `modified`**：更接近「变化全在字段上」，但 0015 的不变式「每条有变化的 lineage 恰好一条标注」随之失效，读者也没法只看 struct 那一行就知道它哪几版变过（AppKit 的 `_appFlags` 改了五六次）。不写两边已经去掉了那面墙，留一个短标记的代价只是几十个字符。
- **只处理含位域的 struct**：机制完全相同，限定反而要多一条判断；不含位域的 33 个同样受益。用户已选所有有名字的字段。
- **在 lineage 层把 struct ivar 拆成字段 lineage**：报告、JSON、breaking-change 判定都会跟着变，ivar 的 identity 也要改；字段级事实只有读头文件的人需要，没必要动比较模型。
- **从渲染文本解析字段名**：名字要从 `int _x : 1;`、`id x0;`、`} freeIndexes;`、带注释的函数指针里抠出来，容易错。字段结构本来就在 `ObjCType` 里，按结构切、用文本核对更稳。
- **字段全无名字时按位置比较**：插入一个字段后面全部错位，读者看到的是一串假的 modified；整体比较至少是真的。

## 影响

### 源码兼容性（source compatibility）

纯新增：只改 `ObjCInterface` 的 `internal` 类型与合并头文件的文字；公开 API 不变。

### ABI 兼容性（条件项）

不适用 —— 本库以 SPM 源码分发，使用方每次重新编译。

### 下游影响

- 本仓库：`ObjCInterface` 的合并头文件输出变化；`ObjCDiffing`、`objc-section` 命令行不受影响（命令行不提供合并头文件）。
- MachOSwiftSection：`swift-section objc evolution --interface` 的输出在本库发版、它抬依赖下限之后跟着变；它的 agent 插件 skill（`AgentPlugins/swift-section/skills/swift-section-cli/references/objc.md`）没写到 `modified` 两边的形状，不用改。
- RuntimeViewer：不用合并头文件，不受影响。

### 文档与示例

使用指南合并头文件一节补一条，术语表 evolution interface 一条改一句，见改动地图。

## API 演进与废弃策略

无公开 API 增删；不需要废弃期，也不需要 major 版本号跃迁。

## 落地步骤

0. **登记提案** —— 改动地图最后一行
   - 依赖：无
   - 行为：提案以 In Progress 出现在两份索引里
   - 验收：`grep -n draft-objc-evolution-ivar-field-annotations Documentations/README.md Documentations/Evolutions/README.md` → 两处命中
   - 证据：两处命中（`Documentations/README.md:39`、`Documentations/Evolutions/README.md:46`）。

1. **切分与记录** —— 改动地图第 1、3、4、7 行，测试文件的切分部分
   - 依赖：步骤 0
   - 行为：
     - `aBitFieldStructSplitsAtEachField`
     - `aNestedStructWithNamedFieldsSplitsRecursively`
     - `aStructWhoseFieldsAreAllUnnamedDoesNotSplit`
     - `anIvarThatIsNotAnExpandedAggregateDoesNotSplit`
     - `aStructBehindAPointerOrAnArraySplits`
   - 验收：先写测试、看它编译失败或变红，再实现；`swift test --filter ObjCEvolutionIvarFieldTests` → 退出码 0
   - 证据：实现前 `swift build --build-tests` 退出码 1，`ObjCEvolutionIvarFieldTests.swift:24:90: error: cannot find type 'ObjCEvolutionAggregateLines' in scope`、`:88:28: … has no member 'recordIvar'`。实现后与步骤 2 一起验收，见下。

2. **字段合并与接入** —— 改动地图第 2、5、6 行，测试文件的组装部分
   - 依赖：步骤 1
   - 行为：
     - `anAddedBitFieldIsAnnotatedOnItsOwnLine`
     - `theStructLineKeepsOnlyABareModified`
     - `aModifiedFieldShowsItsOwnTwoSides`
     - `aRemovedFieldStaysWhereItLastAppeared`
     - `aNestedStructIsTrackedFieldByField`
     - `aChangedShellIsStatedOnTheStructLine`
     - `aChangedShellAloneAnnotatesNoField`
     - `aChangedDeclaratorIsPartOfTheShell`
     - `aNestedShellChangeIsStatedOnTheNestedLine`
     - `anIvarThatStopsExpandingKeepsTheWholeIvarAnnotation`
     - `allUnnamedFieldsKeepTheWholeIvarAnnotation`
     - `fieldsOfAnAddedIvarRepeatNoAnnotation`
     - `aFieldComparesAcrossVersionsTheIvarWasAbsent`
     - `aFieldAnnotationPastTheCapMovesOneLevelDeeper`
   - 验收：先写测试看它变红，再实现；`swift test --filter ObjCEvolutionIvarFieldTests` 与 `--filter ObjCInterfaceTests` → 退出码 0
   - 证据：变红同步骤 1（同一个测试文件，缺类型编译不过）。实现后 `swift test --filter ObjCEvolutionIvarFieldTests` 退出码 0，`Test run with 15 tests in 1 suite passed`；`--filter ObjCInterfaceTests` 见步骤 3。

3. **真实数据** —— 改动地图第 9 行
   - 依赖：步骤 2
   - 行为：
     - `everyChangedLineageHasOneAnnotation`（改为只数字段行以外的标注，并要求每条字段标注所在的 ivar 行也有标注）
     - `bitFieldAddedToAFlagsStruct`（`NSComboBoxCell` 的 `__cbcFlags`：13.0 加了 `_needsUpdatedTextInsets`，`reserved` 从 9 位缩到 8 位）
   - 验收：归档 cache（11.0.1 / 12.0.1 / 13.0）上 `swift test --filter ObjCInterfaceTests` → 退出码 0；同一份三版 AppKit 合并头文件改前改后逐行对比：去掉 struct ivar 块之后其余行完全相同，struct ivar 块里只有字段标注与 struct 行的变化
   - 证据：
     - 变红：只改实现、测试未改时 `--filter ObjCInterfaceTests` 退出码 1，唯一失败是 `ObjCEvolutionInterfaceArchivedCacheTests.swift:72:9: Expectation failed: annotationCount == changedLineageCount`。
     - 变绿：改测试后退出码 0，`Test run with 96 tests in 13 suites passed after 188.937 seconds`。
     - A/B：用一个提交前删掉的临时测试，在改动前后各写出一份三版 AppKit 合并头文件（`/Volumes/DerivedData/Agents.noindex/claude/Probes/ObjCEvolutionIvarFields/{baseline,candidate}.h`，106,552 → 106,648 行）。去掉标注后的代码行：candidate 只多 96 行、0 行减少，全是被删掉的字段放回它最后出现的位置。标注有变化的行：baseline 侧 139 行全在 struct ivar 块内；candidate 侧 235 行全是 struct 行或字段行，只有 1 行例外——`NSPopover` 的 `BOOL _isInDetachingDrag;`，同一块里的对齐列随字段标注右移，内容不变。

4. **文档** —— 改动地图第 10、11 行
   - 依赖：步骤 2
   - 行为：使用指南与术语表写明字段标注
   - 验收：人读；`git diff --stat` 只含这两份文件与本提案
   - 证据：使用指南合并头文件一节加了一条「类型是内联展开的 struct 或 union 的 ivar，变化标在字段上」；术语表 evolution interface 一条注明字段标注不是 lineage；`ObjCEvolutionInterfaceBuilder` 的公开文档注释同步补了一段。

5. **外壳变化也逐字段**（用户看过第一版后追加）—— `ObjCEvolutionFieldTracking.swift`、`ObjCEvolutionContainerLayout.swift` 的 `fieldTrackedLines`、两个测试文件、使用指南
   - 依赖：步骤 2
   - 行为：
     - `aChangedShellIsStatedOnTheStructLine`
     - `aChangedShellAloneAnnotatesNoField`
     - `aChangedDeclaratorIsPartOfTheShell`
     - `aNestedShellChangeIsStatedOnTheNestedLine`
     - `anIvarThatStopsExpandingKeepsTheWholeIvarAnnotation`
     - `structNameDroppedFromTheEncoding`（`NSScroller` 的 `sFlags`：12.0.1 起编码不再带 `_sFlags` 这个名字，位域一个没变）
   - 验收：先写测试看它变红，再实现；`--filter ObjCEvolutionIvarFieldTests` 与 `--filter ObjCInterfaceTests` → 退出码 0；三版 AppKit 头文件里外壳变化的 struct 改为只在 struct 行写外壳两边
   - 证据：
     - 变红：新测试在第一版实现上 4 条失败（`anIvarThatStopsExpanding…` 是守住原行为的，本来就过）。
     - 变绿：`--filter ObjCEvolutionIvarFieldTests` 退出码 0，`Test run with 19 tests in 1 suite passed`。`--filter ObjCInterfaceTests` 100 个里 99 个通过、新的 `structNameDroppedFromTheEncoding` 通过；失败的 1 个是 `stripSynthesizedMethodsRemovesSetters`，见 C1。
     - 三版 AppKit 头文件（`candidate-shell.h`）：5 个外壳变化的 struct 都改为 `modified in 12.0.1: struct _sFlags { … } sFlags; → struct { … } sFlags;` 这样的一行（4 个去掉了名字，`_subsystemContexts` 是数组维度 20 → 18），只剩字段全无名字的 2 个整体标注；比第一版多出 6 行代码，是这几个 struct 里被删字段放回原位。

C1. **检查点：全量测试** —— 依赖：步骤 1–5
   - 验收：`swift test` 全量 → 退出码 0
   - 证据：步骤 5 之后重跑，退出码 1，失败只有下面这一条基线问题；`ObjCInterfaceTests` 100 个全部通过。步骤 5 单跑 `--filter ObjCInterfaceTests` 时 `stripSynthesizedMethodsRemovesSetters` 失败过一次（`ObjCInterfaceTests.swift:238:9`），单独连跑 5 次、全量重跑都通过：它从 `indexer.classNames` 里挑第一个有合成 setter 的类再做子串判断，挑中哪个类随进程而变，与本案改的代码路径无关，未修。第一版时也是退出码 1，唯一失败是 `ObjectiveCSymbolLanguageTests.cAndCPlusPlusStoreLeavesObjectiveCNamesOut()`（`ObjectiveCSymbolLanguageTests.swift:97:9: Expectation failed: filedCNameCount == cNameCount`），其余各组全部通过（`ObjCInterfaceTests` 95 个、`ObjCIndexingTests` 等）。同一条测试在 `next`（`c1a874c`）的临时 detached worktree 上同样失败，是基线就有的问题，与本案无关，未修。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-06 | Created as Draft | 合并头文件里 struct ivar 的 modified 把整个 struct 压成一行，看不出哪个位域变了，要把变化下放到每个字段 |
| 2026-12-06 | 范围：所有有名字的字段 | 用户在「只管含位域的 struct」与「所有有名字的字段」之间选了后者：机制相同，不含位域的 33 处同样受益 |
| 2026-12-06 | Accepted → In Progress | 用户看过方案简报后批准按轻量档开工，做完在本地合进 `next`，不推送、不发版 |
| 2026-12-06 | struct 行保留不带两边的 `modified in X` | 自行决定：保住 0015「每条 lineage 恰好一条标注」的不变式，struct 行仍能看出哪几版变过；两边的长文字不再出现。用户可以推翻 |
| 2026-12-06 | 逐字段的触发条件改为「渲染不止一代」 | 实现时发现 ivar 删掉又加回时 lineage 没有 `modified`，两次的字段不同也该标；按渲染代数判断能覆盖这种情况，渲染没变过的 ivar 也就不必切分比较 |
| 2026-12-06 | 后续项：外壳变化时仍逐字段 | 实测外壳变化多来自 12.0 的类型编码去掉 struct 标签名，51 版里约 12 个 struct ivar 因此整条历史退回整体标注。可以改成外壳变化只在 struct 行写外壳的两边、字段照常逐个比较；超出这次批准的范围，留给用户决定 |
| 2026-12-06 | 实现完成，本地合进 `next` | 步骤 0–4 验收通过，检查点 C1 见落地步骤；按批准不推送、不发版，编号与 Implemented 留到正式收尾 |
| 2026-12-06 | 外壳变化也逐字段；struct 行保留 `modified in X` | 用户看过第一版后选定：外壳变了的那一版在 struct 行写外壳两边（字段用 `…` 代替），字段照常逐个比较，嵌套 struct 同样；不再展开或字段全无名字的仍整体标注。struct 行不带两边的 `modified in X` 经用户确认保留。加为落地步骤 5 |
| 2026-12-07 | 合入 `next`，取号 0019，状态改 Implemented，随 0.10.103 发布 | 用户看过本地合并后正式收尾。取号时 origin 上共享分支的最大编号是 0018。验证在 JH's Mac Studio Ultra 上，对 `git archive` 导出的 `next` 按提交的 `Package.resolved` 解析远端依赖，跑 CI 那组测试（`swift test --skip MachOObjCSectionTests`）：Xcode 26.6 起初编不过——同批发布的审计修复里，一个局部常量与同名方法撞名，Swift 6.3 把方法调用认成了这个常量；改名修复经用户批准单独提交后，Xcode 26.6 与 27.2 的构建与测试原始退出码都是 0，各 403 个测试。文档：使用指南与术语表已登记在头部「配套文档」；不另写实现说明，切分与合并的做法都在本提案的详细设计里；没有新术语。后续项：ivar 删掉又加回、两次外壳不同时，struct 行不写外壳的变化（详细设计已记）；MachOSwiftSection 把依赖下限抬到 0.10.103 后，`swift-section objc evolution --interface` 才用上逐字段标注 |
