# 文档索引

MachOObjCSection 的内部文档。新增或重命名任何文档都必须同步更新这份索引。

面向公众的文档（`README.md`、`LICENSE`、`Changelogs/<版本>.md`）不在此目录，仍在仓库根目录，且使用英文。
`Changelogs/<版本>.md` 是 0.8.204 及之前各版 GitHub Release 的正文；之后的版本只有 tag，不再写（见[发版](#发版)）。

## 目录

- [Evolutions/](Evolutions/README.md) —— 变更提案。一次实质改动一份，从调研到落地全生命周期。
- [Guides/](#使用指南) —— 使用指南。面向调用方，记录怎么用、必须遵守什么契约、有什么坑。
- [Internal/](#实现说明) —— 实现说明。面向维护者，记录最终怎么实现、为什么这么实现、有什么降级。
- [Reviews/CodebaseAudits/](Reviews/CodebaseAudits/README.md) —— 代码库体检账本与各轮报告。每轮体检先读账本决定范围，各轮报告由账本索引。
- [Glossary.md](Glossary.md) —— 项目术语表。本项目自造词与约定用法；跨项目通用术语在全局术语表。

## 提案

| # | 标题 | 状态 |
|---|------|------|
| [0001](Evolutions/0001-objc-rendering-and-indexing-downstreaming.md) | ObjC 渲染层与索引层下沉，并抽出两库共用的公共底座 | Implemented |
| [0002](Evolutions/0002-objc-machofile-genericization-and-cli.md) | ObjC 索引层泛型化到 MachOFile，并提供 objc-section CLI | Implemented |
| [0003](Evolutions/0003-objc-relationship-tables-return-to-application.md) | ObjC 关系反向表移出索引层，归还应用 | Implemented |
| [0004](Evolutions/0004-strip-synthesized-setter-selector-fix.md) | 修正 stripSynthesizedMethods 漏剥 setter 的选择器拼写 | Implemented |
| [0005](Evolutions/0005-adopt-frameworktoolbox-utilities.md) | 改用 FrameworkToolbox 的 Mutex 与字符串工具，删掉本地手搓的副本 | Implemented |
| [0006](Evolutions/0006-objc-api-diff-and-evolution.md) | ObjC API Diff 与多版本 Evolution 追踪 | Implemented |
| [0007](Evolutions/0007-dump-sections-spelling-and-empty-diagnostics.md) | 修正 dump 的 `--sections` 写法，并让空结果不再无声 | Implemented |
| [0008](Evolutions/0008-objc-export-status.md) | ObjC 类与实例变量的导出状态查询 | Implemented |
| [0009](Evolutions/0009-objc-section-release-automation.md) | 推版本 tag 即自动发布 objc-section | Implemented |
| [0010](Evolutions/0010-remove-objc-section-cli.md) | 移除 objc-section 命令行（并入 swift-section） | Accepted |
| [0011](Evolutions/0011-visibility-regions.md) | 标记模式：一次渲染全量声明，并标出每段内容受哪个开关控制 | Implemented |
| [0012](Evolutions/0012-strip-protocol-conformance-members.md) | stripProtocolConformance 剥掉协议声明的全部成员，保留遵循列表 | Implemented |
| [0013](Evolutions/0013-protocol-adoption-compatibility.md) | 协议新采纳另一个协议时按破坏性改动判定 | Implemented |
| [0014](Evolutions/0014-host-supplied-classes.md) | 由宿主补充文件里没有 class object 的类 | Implemented |
| [0015](Evolutions/0015-objc-evolution-interface.md) | 带演进标注的合并 ObjC 头文件 | Implemented |
| [0016](Evolutions/0016-objc-evolution-image-groups.md) | ObjC 演进按 image 组比较，并报出搬家 | Implemented |
| [0017](Evolutions/0017-objc-duplicate-member-selection.md) | 同一容器里的重复成员按来源取舍，内容相同的不再告警 | Implemented |
| [0018](Evolutions/0018-objc-exported-declarations-only.md) | 只打印导出的 ObjC 声明，导出判断改按地址 | Implemented |
| [0019](Evolutions/0019-objc-evolution-ivar-field-annotations.md) | 合并头文件里 struct 与 union 类型的 ivar 逐字段标注变化 | Implemented |
| [0020](Evolutions/0020-objc-comment-structure-marking.md) | 给 ObjC 注释标出种类和各段的角色 | Implemented |

## 使用指南

| 文档 | 说明 |
|---|---|
| [objc-section 使用指南](Guides/ObjCSectionCommandLine.md) | 0002、0006、0007、0014、0015、0016、0017 与 0018 的配套。安装（0.8.204 及之前 Releases 上的预编译二进制，之后的版本从源码构建）与命令行用法（含 snapshot / diff / evolution），以及六条从签名和帮助文本里看不出来的契约：文件模式超类链截断、RW data 不在泛型接口上、分析 cache 需要 MachOKit 0.52.101+、纯 Swift 类的 ivar 记录对不上、baseline 的 formatVersion 契约、dump 的空结果只写 stderr 不改退出码。库调用方另有两节：由宿主补充的类的偏移约定、跳过规则、两个查询入口的分工、偏移未知的 ivar，以及经 stub 注册的两种类的 category 各怎么归位；把 N 个版本合并成带演进标注的头文件时的版本顺序、索引器何时可以释放与实测内存、没有标注的含义、重复成员只写比较的那一条（协议副本让位给类自己的声明），以及可用性宏什么时候写；把每个版本的一组 image 当作一个 API 面时，image 名谁给、组的顺序与中途加入、一个版本内怎么合并、搬家什么时候记、为什么不影响判定，以及两种 `addVersion` 不能混用；只打印导出的声明（0018 的配套）时，只按「确定未导出」动手、`nil` 不是未导出、未导出的类打印成空串而不是 `nil`、类别跟着目标类走、Swift 类按类型元数据判而与 MachOSwiftSection 一致、Swift 类的 ivar 基本都会消失、标记模式投影为空，以及 ivar 的结论为何在打印时才读；标出注释的结构（「给 ObjC 注释标出种类和各段的角色」的配套）时，怎么打开与读回、七种 kind 与各段、标注版为什么要先分离才能显示、范围数的是 UTF-8 字节、无效地址与偏移未知怎么认、宿主措辞的 ivar 偏移注释怎么切、能和标记渲染叠用，以及演进头文件不标；索引只留记录、成员打印时才解析（RuntimeViewer 的索引瘦身提案的配套）时，旧查询换成哪个入口、每次取 info 都是现解析、批量打印要自己建一次性的解析会话且不要长留、镜像模式下读到的是打印那一刻的运行时状态，以及 `machO` 要一直可读；类型编码里的 C++ 记录（RuntimeViewer 提案 `cplusplus-records-from-objc-encodings` 的配套）时，判定只有 `true` 有意义、虚表指针只在带字段名的编码里认得出、判定不改列表，以及只打印的成员与完整定义逐字一致；查子类与采纳者（MachOSwiftSection 提案 `type-relationship-queries` 的配套）时，关系表点名要才建、只说自己的镜像，分类加上的采纳怎么记，以及越过镜像的父类链能走多远；成员列表与成员标记（MachOSwiftSection 提案 `member-addresses-and-type-interface` 的配套）时，键为什么只在一个声明里唯一、哪些成员没有地址、方法与属性为什么会有同一个地址 |

## 实现说明

| 文档 | 说明 |
|---|---|
| [ObjC 渲染层与索引层的实现说明](Internal/ObjCRenderingAndIndexingImplementation.md) | 0001 的配套，已按 0005 订正。三个新 target 的分层与依赖方向、Linux 为什么其实早就断了、锁为什么改用 `@Mutex`、事件通道合并，以及与提案不一致之处；2026-12-09 补记索引瘦身（RuntimeViewer 提案）：prepare 之后只留记录、成员打印时按需解析，一次性解析会话的缓存范围、键与锁，镜像模式读打印那一刻的运行时状态，以及实测；2026-12-17 补记 C++ 记录的判定与只打印成员（RuntimeViewer 提案）：两条依据的 clang 出处、为什么每份拼写都判、为什么不改列表，以及成员与完整定义走同一条路；2026-12-26 补记关系表：点名要才建，以及为什么在走查时记、与事件流并存；2026-12-29 补记成员列表与成员标记共用的键 |
| [泛型化到 MachOFile 的实现说明](Internal/ObjCMetadataSourceGenericization.md) | 0002 的配套。`ResolvedSource` 这个 associatedtype 为什么是被逼出来的、IMP 地址抽象边界为何前移、渲染层为何选泛型而非 existential，以及落地时发现的两个上游缺陷。2026-10-27 补记核心 target 的例外：0014 的补充类读取追加在上游文件 `Support/ObjCDump.swift` 末尾；2026-10-31 补记第二处，ivar 偏移变量位置的读取同样追加在那里；2026-12-09 补记建成员数组的 `compactMap` / `flatMap` 改为按元素数分配 |
| [ObjC API Diff — 设计与已知局限](Internal/ObjCAPIDiffDesignAndLimitations.md) | 0006 的配套。双键设计与键格局（即持久化格式）、与 SwiftDiffing 的六处有意语义差异（method 换签名报 modified、superclass 伪成员等）、六条已知局限（无访问控制之别、ivar 布局变化不可见等）；0016 的配套部分：一个版本的几个 image 怎么合并（同名类、同名 category、各 image 自带的 protocol 副本）、搬家怎么记、为什么不影响判定；0017 的配套部分：链接器并进类的 category 为什么让一个类里同一个属性有好几份、取哪份、何时告警 |
| [ObjC 导出状态的判定 — 判据、边界与实测](Internal/ObjCExportStatusResolution.md) | 0008 与 0018 的配套。为什么只有类和 ivar 能判（协议符号一律 private extern，分类无符号）、为什么改按地址判（纯 Swift 类没有 `_OBJC_CLASS_$_`，Swift 的 ivar 偏移变量是 `$s…Wvd`；offset 口径怎么换；与 MachOSwiftSection 逐个一致的核对）、三处反直觉边界（per-image 语义与 NSArray、零导出算「无信息」、不用前缀搜索的正确性理由）、打印时怎么用这些结论（类别跟着目标类走、标记模式为何用 `markAtoms`），以及建索引的实测开销与 ivar 的结论为何不在 `prepare()` 里算 |
| [dyld cache 里的指针槽位必须先解码](Internal/DyldCachePointerSlotDecoding.md) | 一次 bug 修复的记录，没有提案。cache 里的指针槽位存的是 slide info 编码（v5 起是相对 cache 起点的偏移，不是地址），必须先经 `resolveRebase` 解码。内容包括：macOS 14.4–15.3.2 上 `objc` 命令 SIGTRAP、11.x–14.3.1 上协议方法丢名的根因，各版本受影响的范围，为什么 CI 上测不到，以及验证数据 |
| [指向本镜像导出符号的 bind 槽位](Internal/SelfBindPointerSlots.md) | 一次 bug 修复的记录，没有提案。用 `-interposable` 链接的 dylib（模拟器 runtime 的框架）以 bind 指向自己导出的类、metaclass 与 ivar offset，读取器原来只解 rebase，iOS 18.5 模拟器 UIKitCore 的 classlist 里 1,586 个条目因此丢失或读错。内容包括：`resolveRebase` 对四种槽位的答法与不要先判 `isBind` / 原值的规则，各版本模拟器的数量，修复前的症状与对 MachOSwiftSection 布局的影响，验证数据 |
| [相对方法列表的选择器引用也是指针槽位](Internal/RelativeMethodListSelectorReferences.md) | 一次 bug 修复的记录，没有提案。磁盘上的相对方法列表里，方法名是到选择器引用槽位的偏移，槽位存的是链式修复编码，要按指针宽度读出再经 `resolveRebase` 解码。内容包括：arm64_32 镜像的方法名为什么全部读成空、64 位为什么只是碰巧读对、来历，以及钉住它的两个小样本 |
| [零填充内存，以及排在它之后的目标](Internal/TargetsBehindZeroFilledMemory.md) | 一次 bug 修复的记录，没有提案。单独的文件里，段排在零填充内存之后时，离镜像起点的距离不等于文件偏移。内容包括：相对字段与 rebase 各该怎么换算、为什么只拿库测试发现不了可执行文件的那一处，以及钉住它的 8 种组合 |
| [代码审查的已裁决清单](Internal/CodeReviewAdjudications.md) | 审查报出、判定为不修或误报的问题，连同理由与推翻条件。每次审查先对照它，已裁决且理由仍成立的直接跳过 |
| [relative list of lists 的列表不一定和镜像 header 在同一个文件](Internal/RelativeListsAcrossSubCacheFiles.md) | 一次 bug 修复的记录，没有提案，移植自上游 `10b3dd5`。macOS 26.4 起 cache 把每组镜像的数据单独放进 `.dylddata` 文件，类的属性表、协议表与 header 不在同一个文件；读取器只在 header 所在文件里找，离线读时被别的镜像加过 category 的类（NSView、NSWindow、NSString 等）丢掉全部实例属性和协议列表。内容包括：各版本 cache 的布局与修复前后的数字、受影响的范围、同 PR 的 `ff936fa`（同一镜像的多张列表全部读入）为什么当时没移植、后来随上游 0.8.2 合入（0.8.200），以及验证与耗时数据 |
| [dyld cache 里相对方法名的起算点随版本而变](Internal/DyldCacheRelativeMethodNameBase.md) | 一次 bug 修复的记录，没有提案。cache builder 写的相对方法列表（flag `0x40000000`）里，方法名在 macOS 12 起从选择器基址 `@selector(🤯)` 算起，在 macOS 11 从字段自身算起；macOS 11 的 cache（`objc_opt_t` v15）不记基址，读取器原来就从 cache 开头算，11.x 上类和分类的方法名全部读成乱码。内容包括：按 objc 优化数据的版本而不是「有没有基址」判定、读不到时留空不猜、进程内按运行时版本判定，Apple 源码与 cache 实测的证据，受影响的范围，来历，以及验证数据 |
| [交叉引用的 ObjC 层](Internal/ObjCCodeReferences.md) | MachOSwiftSection 提案 move-cross-reference-layers 的配套。`ObjCCodeReferences` 是什么、为什么单独一个 target、接口只开 `Internals` SPI 给 MachOSwiftSection、两条源码规则；怎么工作见 MachOSwiftSection 的模块文档 |
| [`swiftClassFlags` 留在类布局里](Internal/SwiftClassFlagsInClassLayout.md) | 合并上游 0.10.0 时定下的兼容处理，没有提案。上游 0.9.0 的 `fa97301` 把 `swiftClassFlags` 移出 `ObjCClass64/32.Layout`，改由 `swiftClassFlags(in:)` 另读；本 fork 留着这个字段，因为 MachOSwiftSection 在比较它。内容包括：上游为什么删、本 fork 为什么不跟、多读 4 字节的代价、`swiftClassFlags(in:)` 为什么改成直接取字段，以及什么时候可以跟上游删 |
| [`SymbolLanguage.objectiveC` 在这里定义、加载时注册](Internal/ObjectiveCSymbolLanguage.md) | MachOKitExtensions 提案 0004 split-symbol-language 的配套。ObjC 符号名的判断规则从 MachOKitExtensions 搬来，`MachOObjCSectionC` 的 constructor 在镜像加载时向它的注册表登记 `.objectiveC`；为什么用 `@_cdecl`、怎么单独跑测试 |
| [读损坏的二进制不崩溃、不卡死](Internal/DamagedBinaryReading.md) | 一组 bug 修复的记录，没有提案，来自 2026-12-05 的代码体检。被读的二进制里条目数、长度、名字指针或超类坏了，读取器原来会 `try!` / `preconditionFailure` 崩溃、读映射之外的内存，或沿成环的超类链永不返回。内容包括：读取辅助函数「列表读成空、单值读成 `nil`」的规则、只在映射内找 C 字符串的结尾、方法表遍历遇到对不上的表头就结束、超类链按类名防环、`>` 在 `<` 之前的类型名照原样打印，修复前后的对照，用现编 dylib 改字节、在子进程里抓崩溃的测试做法，以及后来补上的几种：表的偏移指到文件之前、条目数放不进 `Int`（2026-12-24），节头与段命令里的地址、大小、偏移放不进 `Int`（2026-12-27） |
| [进程内只读 `class_rw_t` 的前 16 字节](Internal/ClassReadWriteDataAllocation.md) | 一次 bug 修复的记录，没有提案。macOS 27 的运行时给一个类只分配 `class_rw_t` 的前 16 字节，读取器原来探、读 32 字节：平常看不出，在可读内存末尾、`libgmalloc` 或 AddressSanitizer 下读成没有名字没有方法，或中止进程。内容包括：各场合的症状与实测数量、为什么两个多余的公开字段留着且一律为 0，以及怎么造出这个场面来测 |
| [dyld cache 镜像查找表只存值](Internal/DyldCacheImageLookupLifetime.md) | 一次 bug 修复的记录，没有提案，来自 2026-12-05 的代码体检。按地址、按 ObjC header 序号查镜像的表挂在 cache 文件句柄上，原来存的 `MachOFile` 反过来持有句柄，读过的 cache 永不释放。内容包括：表里只存镜像路径与偏移、命中时现造 `MachOFile`，镜像在别的子 cache 文件里时怎么打开才不成环，测试怎么证明 cache 被释放，以及改动前后的耗时对比 |
| [读字节只走 MachOKit 的映射](Internal/ReadingThroughMachOKitMapping.md) | 一次 bug 修复的记录，没有提案，关闭 2026-12-05 体检待确认的 #11。核心 target 原来为读过的每个文件另开一份内存映射、打开用 `try!`，macOS 27 的 cache 有 80 多个文件，`swift-section interface` 读 AVKit 等框架时在默认 256 个描述符下耗尽而退出。内容包括：一律经 `MappedFileBytes` 读 MachOKit 已有的映射、偏移口径不变、字节为什么要持有取自的实例、症状与根因、在子进程里压低描述符上限的测试做法，以及验证数据 |

## 发版

objc-section 不再单独发布：它已并入 MachOSwiftSection，成为 `swift-section objc`。最后一个带预编译二进制的
GitHub Release 是 0.8.204。从 0.8.205 起，库的新版本只推一个 tag：

1. 版本号按 [fork numbering](Glossary.md#fork-numberingfork-版本号) 把第三段的后两位加一。
2. 先推 `next`，再把 `main` 快进到要发布的提交（`git push origin next:main`）。推 `main` 会触发 `ci.yml`（只改了文档时不触发），
   等它通过再打 tag。`ci.yml` 跑在维护者的 Mac Studio Ultra 上（自托管 runner，标签 `machoobjcsection-ci`），
   要在那台的构建队列里排队；fork 来的 PR 用 GitHub 的 `macos-26`。仓库设置里「外部贡献者的运行都要批准」不能放宽：
   PR 跑的是它自带的工作流文件，能自己指定跑在哪台，批准之前先看它有没有改 `.github`。
3. 在这个提交上打 annotated tag，说明写成 `<版本> — <一句话概括>`，与之前的 tag 一致，然后推送 tag。

**已发布的接口不在这样的版本里删，公开的和 `@_spi` 的都一样。** 已发布的 MachOSwiftSection 用着这些接口，它的依赖范围开放到
本库的下一个 minor（例如 `"0.10.105" ..< "0.11.0"`）。所以只递增第三段的版本里，已发布的接口只标废弃；删除或做不兼容的修改，
等前两段跟着上游变的那次发版（现在是 0.10.x，下一次就是 0.11 或更高）。0.10.105 删了公开的 `ObjCInterfaceIndexer.classGroup(forName:)`，
已发布的 MachOSwiftSection 0.28.0 全新解析依赖后就编不过了，而且没有任何 CI 会报。
[0003](Evolutions/0003-objc-relationship-tables-return-to-application.md) 决策日志里「破坏性变更靠与 RuntimeViewer 同批次协调、随第三段递增发布」的做法由这一条取代。

不改 `Sources/objc-section/Version.swift`（停在 0.8.204），不写 `Changelogs/<版本>.md`，不建 GitHub Release。
推 tag 不会触发任何工作流：发布用的 `release.yml` 和给它把关的 `version-check.yml` 已经删除，它们由
[0009](Evolutions/0009-objc-section-release-automation.md) 建立，按 [0010](Evolutions/0010-remove-objc-section-cli.md)
退役。命令行本身仍按 0010 的原计划，等 swift-section 发版之后再删。
