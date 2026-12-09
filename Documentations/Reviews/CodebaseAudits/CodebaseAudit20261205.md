# 代码库体检 2026-12-05

- **分支与提交**: `next` @ `34d2380`（工作树干净）
- **范围**: 改动集（自 `774b2ba` 起近 30 天，56 个提交、42 个源文件，含从上游合入的 0.10.0）；轮转深审除命令行外的全部 10 个模块（约 20,600 行）；全仓机械扫描
- **降级**:
  - 未装 `jscpd` / `pmd`，重复全靠 finder 判断（finder 用临时脚本做了滑窗粗筛）。
  - 子 agent 预算用满（5 个 finder、3 个复核），补漏由主线程做，没有另派 agent；补漏重看了 `CacheImageAddressTable`、识别器的 selector 待定表、`ObjCSwiftImportNotes` 与 `ObjCInterfaceBuilder` 的改动，没有新发现。
  - 本地 `main` 落后于 `origin/main`，「是否在默认分支」一律以 `origin/main` 为准。
  - `Sources/objc-section/`（按提案 0010 待删除）与 `Benchmarks/` 本轮没审。
- **对照已裁决清单**: 跳过 2 条（`MachOImageCache` 只按镜像序号做 key；索引器按名字存类和分类），理由仍成立。

## 总评

首次体检。fork 自己的上层（渲染、索引、diff）整体干净，diff 与 baseline 的格式契约守得住，没有发现判定不一致。问题集中在两处：

- 一是 11 月为提速新加的 dyld cache 查找表有引用环，每份打开过的 cache 都不会释放，已随 0.8.206 发布。
- 二是读取层对畸形或截断输入的防御很薄，`try!`、`preconditionFailure`、不检查范围的指针读取都会让整个进程退出，大多是上游代码。

最该先处理的是 #1（泄漏）和 #2、#6（低成本就能修掉的卡死与崩溃），其次是 #7（`uint8_t` 的 ivar 渲染成 `BOOL`，影响面广）。

## 严重 bug

### 1. dyld cache 查找表与 `MachOFile` 互相持有，打开过的 cache 永不释放

- **位置**: `Sources/MachOObjCSection/Util/DyldCacheImageLookup.swift:16`、`:29`、`:31`（配合 `Util/OwnerAttachedValues.swift:36`）
- **判定**: CONFIRMED
- **失败场景**: 查找表以 RETAIN 关联对象挂在 cache 文件句柄的 identity box 上，表里强引用 `MachOFile`；从 cache 造出的 `MachOFile` 又强持有同一个 identity box（MachOKit `MachOFile.swift:90`、`:141`）和 `DyldCache`。只要对一份 cache 调过一次 `machO(containing:)` 或 `_machO(at:)`（跨镜像解析类、协议、分类，或读 relative list 都会走到），这份 cache 连同它的几千个 `MachOFile` 和内存映射就不再释放。非 ObjC 平台的 `WeakKeyStrongValueMap` 回退同样成环。
- **能复现吗**: 能。打开 cache，调一次 `machO(containing:)`，丢掉所有外部引用，用 weak 引用观察 `DyldCache` 不被释放。
- **新的还是旧的**: 引入于 `99edbb1`（2026-11-06，perf: find a dyld cache image by address or header index in tables built once per cache），本轮窗口内新出现；已随 0.8.206 发布，在 `origin/main` 上。
- **值不值得修**: 修。RuntimeViewer、跨版本 diff、测试都在一个进程里反复打开 cache，内存只增不减；文件头注释写的「goes away with it」与事实不符。
- **以前修过吗**: 没有。之前的实现每次查询都重建，不缓存，也就没有环。
- **同类实例**: `Util/FileHandleHolder.swift` 同样把值以关联对象挂在 identity box 上，值是 `MemoryMappedFile`，看起来不回指 box（未复核）。

### 2. 超类链成环时 `prepare()` 死循环

- **位置**: `Sources/ObjCIndexing/ObjCInterfaceIndexer.swift:654`
- **判定**: CONFIRMED
- **失败场景**: 畸形文件里某个类的 `superclass` 指回自己或链上更早的类 → `infoWithSuperclasses` 的 `while` 不终止，结果数组无界增长 → 索引器卡死并耗尽内存，`swift-section objc` 与 RuntimeViewer 跟着卡住。`objcSuperClass(of:)` 本身不防环（`MachOFile+ObjCMetadataSource.swift:35`）。
- **能复现吗**: 能。把一个类的 `superclass` 槽改成指向自己即可。
- **新的还是旧的**: 引入于 `85d71f6`（Mx-Iris，2026-08-10），早已存在，在 `origin/main` 上。
- **值不值得修**: 修。只有畸形或被篡改的文件能触发，但修法很便宜，同文件 `:464-467` 已有现成的 `visitedClassNames` 写法。
- **以前修过吗**: 没有。防环只在 `130a9d5`（2026-10-27，提案 0014）里加给了宿主补充类那条路，主路径一直没有。
- **同类实例**: 全仓沿超类链的循环只有这两处，另一处已防环。

### 3. 对外部文件读取用 `try!`，畸形或截断文件直接崩溃

- **位置**: `Sources/MachOObjCSection/Extension/_FileIOProtocol+.swift:26`、`52`、`75`、`103`、`128`、`135`、`148`、`156`、`165`、`187`、`206`、`229`、`251`；`Sources/MachOObjCSection/MachOFile+ObjectiveC.swift:68`
- **判定**: CONFIRMED
- **失败场景**: swift-fileio 越界时抛 `offsetOutOfBounds`（`MemoryMappedFile.swift:83`、`:188`），不会返回空或截断。列表头的 `count` 被改大 → `readDataSequence` 越界 → `try!` 崩溃；截断文件里 `objc.methods` 直接 `try! machO.fileHandle.readData(offset: __objc_methlist.offset …)`（`:68`）。`MachOFile+ObjectiveC.swift:280`、`:385` 读的是已经用 `try?` 限好范围的切片，安全；`ObjCProtocolProtocol.swift:289`、`:294`、`ObjCIvarProtocol.swift:55` 没有找到能越界的路径。
- **能复现吗**: 能，篡改一个方法列表头的 `count`，或截断文件到 `__objc_methlist` 中间。
- **新的还是旧的**: 引入于 `6e50db0` / `b9261b2`（p-x9，2025-07-26），上游代码，早已存在。
- **值不值得修**: 修。下游对整台机器批量 dump 时，一个坏文件会让整个进程退出。这是上游代码：修了要在 `ObjCMetadataSourceGenericization.md` 的例外清单里登记，或提给上游。
- **以前修过吗**: 上游 `a11b232`（2025-10-12）把 `_readClasses` 改成了 `try? fileHandle.fileSlice`，分类和协议跟着用了切片，`:68` 的方法列表没跟着改。

### 4. `MemoryMappedFile.readString(offset:)` 不检查偏移是否在映射内

- **位置**: `Sources/MachOObjCSection/Extension/_FileIOProtocol+.swift:283`
- **判定**: CONFIRMED
- **失败场景**: 独立文件里 `fileHandleAndOffset(forOffset:)` 只加上 `headerStartOffset`（`MachOFile+.swift:64`），不做范围检查；name / types / attributes 指针 rebase 到文件之外 → `ptr.advanced(by:)` 读映射外内存，段错误或读出垃圾串。调用点遍布方法、属性、ivar、协议、分类的读取。
- **能复现吗**: 能，把一个 ivar 或方法的 name 指针改到文件末尾之外。
- **新的还是旧的**: 引入于 `6e50db0`（p-x9，2025-07-26），上游代码，早已存在。
- **值不值得修**: 修，与 #3 一起做。
- **以前修过吗**: 没有。
- **同类实例**: #10（`ObjCCodeReferences` 里三处只验 1 字节就 `String(cString:)`）。

### 5. 方法列表的 entsize 与种类对不上时 `preconditionFailure()`

- **位置**: `Sources/MachOObjCSection/MachOFile+MethodList.swift:87-88`、`Sources/MachOObjCSection/MachOImage+MethodList.swift:78`
- **判定**: CONFIRMED
- **失败场景**: `__objc_methlist` 里一张表头 flags 为 0（指针格式）、entsize 写成 16 → 迭代 `objc.methods` 时 trap。正常编译出的文件不会触发。
- **能复现吗**: 能，改一个字节即可。
- **新的还是旧的**: 引入于 `612e58f` / `f84d433`（p-x9，2024-05-24），上游代码，早已存在。
- **值不值得修**: 修。改成返回 `nil` 结束迭代，成本很低。
- **以前修过吗**: 没有。

### 6. 类型编码里 `>` 出现在 `<` 之前时渲染崩溃

- **位置**: `Sources/ObjCDeclarationRendering/ObjCDump+SemanticString.swift:758-760`
- **判定**: CONFIRMED
- **失败场景**: 对象类型名形如 `@"A>B<C"` 或 `@"><"` → 外层条件只分走首尾是 `<`、`>` 的情况，这里 `firstIndex(of: "<")` 在 `lastIndex(of: ">")` 之后，`name[protocolStartIndex..<protocolSuffixIndex]` 下界大于上界，trap。
- **能复现吗**: 能，渲染一个带这种类型编码的 ivar 或属性。
- **新的还是旧的**: 引入于 `85d71f6`（Mx-Iris，2026-08-10），早已存在。
- **值不值得修**: 修。只有畸形输入能触发，但只需多判一个先后关系。
- **以前修过吗**: 没有。
- **同类实例**: 全仓只此一处。

### 7. `unsigned char` / `uint8_t` 的 ivar 被渲染成 `BOOL`

- **位置**: `Sources/ObjCDeclarationRendering/ObjCDump+SemanticString.swift:314`
- **判定**: CONFIRMED
- **失败场景**: 编码为 `C` 的 ivar 走 `[.char, .uchar].contains(type)` → 生成的头文件写成 `BOOL _flags;`，并绕过 `cTypeReplacements`；方法参数那条路（`:643-644`）正确输出 `unsigned char`，同一类型两处渲染不一致。
- **能复现吗**: 能，任何带 `uint8_t` ivar 的类。
- **新的还是旧的**: 引入于 `85d71f6`（2026-08-10），写法照搬自依赖 swift-objc-dump 的 `ObjCIvarInfo.swift:71`、`:87`。早已存在。
- **值不值得修**: 修。`c` 当 `BOOL` 是 class-dump 的惯例，`C` 不是——`BOOL` 从来不是 `unsigned char`。影响所有带字节型 ivar 的类，属于主流程结果错误。swift-objc-dump 那边同样的写法可以另报。
- **以前修过吗**: 没有。仓库的文档与测试里都没有说明这是有意为之。

### 8. 独立文件里分类类名的回退查找用错了地址口径

- **位置**: `Sources/MachOObjCSection/Protocol/Category/ObjCCategoryProtocol.swift:93-102`
- **判定**: CONFIRMED
- **失败场景**: MachOKit 的 `Symbol.offset` 实际是 `n_value`，即 VM 地址（`MachOFile+Symbols.swift:174`），回退分支在独立文件里却传文件偏移；cache 分支补了 `sharedRegionStart`，是对的。可执行文件（`__TEXT` vmaddr 为 0x100000000）永远匹配不上 `__CATEGORY_` 符号，类名为 `nil`。
- **能复现吗**: 能，但要先让主路径 `_readClassName` 读不出类名，且文件保留了局部符号。
- **新的还是旧的**: 引入于 `613e701`（p-x9，2024-12-21），上游代码，早已存在。
- **值不值得修**: 待确认。触发面窄，修法简单（换成 VM 地址）。MachOKit 里 `symbol(for:)` 的注释写「File offset」与实现不符，值得一并报给 MachOKit。
- **以前修过吗**: 没有。

### 9. 32 位进程内读 `list_array_tt` 时列表指针起点错位

- **位置**: `Sources/MachOObjCSection/Model/Method/ObjCMethodArray.swift:44`、`Sources/MachOObjCSection/Model/Property/ObjCPropertyArray.swift:44`
- **判定**: CONFIRMED
- **失败场景**: objc4 的 `array_t { uint32_t count; Ptr<List> lists[0]; }`（`objc-runtime-new.h:1687-1689`）在 32 位下列表指针从偏移 4 起，代码写成 0 → arm64_32 进程（watchOS）里读带 `class_rw_ext_t` 的类时，`count` 被当成第一个列表指针，方法表与属性表错位或崩溃。
- **能复现吗**: 能，需要在 arm64_32 进程内读一个运行时加过分类的类。
- **新的还是旧的**: 引入于 `3652e30` / `89786c1`（p-x9，2024-11-01），上游代码，早已存在。
- **值不值得修**: 修，成本低；但只影响 watchOS 进程内读取，目前没有已知下游在那里跑。
- **以前修过吗**: 协议那份（`ObjCProtocolArrayProtocol.swift:49`）在上游 `e969871`（2024-12-01）里写成了 4，方法和属性两份没跟着改。
- **同类实例**: `ObjCProtocolArrayProtocol.swift:49-50` 起点对了，但元素按 `UInt64` 读，32 位下仍会错位（未复核）。

### 待确认

以下 4 条机制真实存在，后果是崩溃，但触发条件没有证实。

#### 10. `ObjCCodeReferences` 三处只验 1 字节可读就 `String(cString:)`

- **位置**: `Sources/ObjCCodeReferences/ObjCImageSections.swift:89-91`、`ObjCCodeReferenceRecognizer.swift:271-272`、`ObjCInstanceVariableNames.swift:106-108`
- **判定**: PLAUSIBLE
- **失败场景**: `FileCrossReferenceMemory.bytes` 只校验那 1 字节落在 region 内；字符串跨出 region 后接着读同一文件的映射，到 EOF 后页内补零。只有文件大小恰好页对齐、字符串贴着文件末尾且没有 NUL 时才越界，崩不崩还要看映射后面的 VM 布局。
- **能复现吗**: 缺证据：需要造一个这样的文件跑一次扫描。真实系统二进制碰不到。
- **新的还是旧的**: 引入于 `e1e1f30`（2026-11-19，从 MachOSwiftSection 搬来），本轮窗口内新出现，已发布。
- **值不值得修**: 待确认。同文件的 `selectorString(atRuntimeAddress:)` 已有按 `mappedLength` 限长的写法，可以直接复用。
- **以前修过吗**: 没有。

#### 11. 打开映射文件用 `try!`

- **位置**: `Sources/MachOObjCSection/Extension/MachOFile+.swift:25`、`Extension/DyldCache+.swift:28`、`Extension/FullDyldCache+.swift:28`
- **判定**: PLAUSIBLE
- **失败场景**: 句柄是懒打开的；MachOKit 解析完到第一次读 ObjC 数据之间，文件被删除或替换、文件描述符耗尽、mmap 失败 → 崩溃，而不是返回 `nil`。
- **能复现吗**: 缺证据：要在这段间隙里删掉文件，或在文件描述符打满时调用。
- **新的还是旧的**: 引入于 `8378703`（p-x9，2026-02-09），上游代码，早已存在。
- **值不值得修**: 待确认；批量处理大量文件、文件描述符紧张时可能遇到。
- **以前修过吗**: 没有。

#### 12. 进程内 ivar 名与协议 `mangledName` 强制解包

- **位置**: `Sources/MachOObjCSection/Protocol/Ivar/ObjCIvarProtocol.swift:105`、`Protocol/Protocol/ObjCProtocolProtocol.swift:61`
- **判定**: PLAUSIBLE（`offset`、`type` 已有 `> 0` 守卫，只剩这两处）
- **失败场景**: 字段为 0 → `ptr!` 空指针崩溃。objc4 注明 `ivar.name may be nil for anonymous bitfields etc.`（`objc-runtime-new.mm:8208`）。
- **能复现吗**: 缺证据：clang 发射 ivar 列表时是否真会留下 name 为空的条目，需要实例确认。
- **新的还是旧的**: 引入于 `b5e7eb6`（2024-05-28）、`5b2cd38`（2024-08-25），p-x9，早已存在。
- **值不值得修**: 待确认；修法是改成 `guard`，成本低。
- **以前修过吗**: 没有。

#### 13. 类按含 `swiftClassFlags` 的 `Layout` 读，比 `class_t` 多读 4 字节

- **位置**: `Sources/MachOObjCSection/Protocol/Class/ObjCClassProtocol.swift:142`、`:165`、`MachOFile+ObjectiveC.swift:366`
- **判定**: PLAUSIBLE
- **失败场景**: 进程内，类或 stub class 正好贴着未映射的页 → 越页读，段错误。独立文件里数据段后面总有 `__LINKEDIT`，读不出文件。
- **能复现吗**: 缺证据：要找到一个类或 stub 位于映射末尾的真实镜像。
- **新的还是旧的**: 引入于 `c145fdd`（2024-12-05）/ `2ec9f20`（2024-08-19），p-x9；`swiftClassFlags` 留在 `Layout` 里是本 fork 有意为之。
- **值不值得修**: 建议不修，见文末「建议不修」。
- **以前修过吗**: `SwiftClassFlagsInClassLayout.md` 记过多读 4 字节的代价。

## 规则

### 新增违规（本轮窗口内）

| 规则 | 位置 | 说明 |
|------|------|------|
| 上游 `MachOObjCSection` target 不碰，fork 新增放自己的 target（`Internal/ObjCCodeReferences.md`；例外清单见 `Internal/ObjCMetadataSourceGenericization.md`） | `Sources/MachOObjCSection/Util/CacheImageAddressTable.swift`、`Util/DyldCacheImageLookup.swift`、`Util/OwnerAttachedValues.swift`（2026-11-06）、`Support/SymbolLanguage+ObjectiveC.swift`（2026-11-19） | 例外清单只登记了 `Support/ObjCDump.swift` 末尾两段。`ObjectiveCSymbolLanguage.md` 说明了第四个文件为什么放这里，但没登记成例外；其余三个在文档里查不到放置理由 |
| 任何缩写都不允许（全局指令「编码风格」） | `Sources/ObjCCodeReferences/ObjCMethodNames.swift:90-91`、`:134-135` | `metaReadOnlyData`、`metaImage`、`metaFile` 把 metaclass 截成了 meta |

### 存量

- **同一条 fork 边界规则**：`Support/MemoryProbe.swift`（2026-06-07）同样没登记。`Documentations/Evolutions/0002-objc-machofile-genericization-and-cli.md:359` 说 `MachOObjCSectionRepresentable` 是上游文件，但它是 fork 在 `3bd3996`（2026-04-24）加的，例外清单因此记错了边界。
- **文档与代码同批次（全局指令「文档维护」）**：`Sources/ObjCIndexing/ObjCInterfaceIndexer.swift:492` 的注释引用 `Documentations/ResolvedIssues/...`，本仓库没有这个目录，那份文件在 RuntimeViewer 仓库里（2026-08-10 引入）。
- **缩写，检查式之外**：fork 代码里还有约 60 处，F3 估计，不是检查式计数。`info` 约 35 处，多由依赖 ObjCDump 的类型名 `ObjCClassInfo` 等派生而来；`ivar`、`imp` 约 20 处。

| 规则 | 模块 | 本轮 | 上轮 | 变化 |
|------|------|------|------|------|
| 局部变量不缩写（检查式） | MachOObjCSection | 77 | — | 首轮 |
| 局部变量不缩写（检查式） | ObjCIndexing | 3 | — | 首轮 |
| 局部变量不缩写（检查式） | ObjCDeclarationRendering | 2 | — | 首轮 |
| 泛型参数不用单字母 | MachOObjCSection | 3 | — | 首轮 |
| 不用 `print` 打日志 | objc-section | 5 | — | 首轮；都是命令行的标准输出，不算日志 |
| SwiftLint 告警 | MachOObjCSection | 109 | — | 首轮 |
| SwiftLint 告警 | ObjCDeclarationRendering | 54 | — | 首轮 |
| SwiftLint 告警 | ObjCDiffing | 23 | — | 首轮 |
| SwiftLint 告警 | ObjCInterface | 17 | — | 首轮 |
| SwiftLint 告警 | objc-section | 13 | — | 首轮 |
| SwiftLint 告警 | ObjCIndexing | 9 | — | 首轮 |
| SwiftLint 告警 | ObjCCodeReferences、ObjCOutputTransformer | 各 7 | — | 首轮 |
| SwiftLint 告警 | ObjCTypeIndexing、ObjCMetadataSource | 4、2 | — | 首轮 |

SwiftLint 告警按规则看，最多的是 `pattern_matching_keywords` 38、`force_try` 22、`trailing_comma` 22、`unneeded_parentheses_in_closure_argument` 20、`prefer_self_in_static_references` 19。手写 Logger、`ObjCCodeReferences` 把地址变成指针、写 `swift_` 字面量、先判 `isBind`，都是 0。

## 代码异味与层次

### `ObjCInterfaceIndexer.prepare()` 过长且内部重复

- **位置**: `Sources/ObjCIndexing/ObjCInterfaceIndexer.swift:249-617`
- **问题**: 一个函数 369 行。`:370-391` 与 `:427-445` 两段「报告关系事件」逐字相同，`setObjCType` 的 struct 与 union 分支是复制粘贴（`:262-287`）。
- **代价**: 改事件格式要同时改两处，漏改一处，列表类和宿主补充类的事件就会不一致。
- **更简单的形状**: 抽出 `report(classInfo:isSwiftStable:)` 与 `collectTypes(of:)`，struct 与 union 共用一个按名字取优的函数。
- **四问**: 结构属实；引入于 2026-08-10 / 10-27（Mx-Iris）；中等收益，适合下次动索引器时顺手做；不是刻意保留。

### `ObjCInterfaceBuilder` 9 个签名逐个传同一组参数

- **位置**: `Sources/ObjCInterface/ObjCInterfaceBuilder.swift:116-560`
- **问题**: 6 个公开入口加 3 个 `render*`，逐个传 `options`、`cTypeReplacements`、`ivarOffsetCommentBuilder`、`swiftImportNotes`。
- **代价**: 加一个参数要改 9 个签名。已经漂移：`:140`、`:359` 文档注释里写的签名缺了 `swiftImportNotes`。
- **更简单的形状**: 收成一个 `ObjCRenderingRequest` 值，入口只收它。
- **四问**: 属实；`swiftImportNotes` 是 2026-11-17 / 11-23 加的；改公开签名属于破坏性改动，适合在下一次破坏性版本里做，文档注释的漂移可以现在修；不是刻意保留。

### 「锁外构建、锁内先到者胜」的双检缓存写了 6 份

- **位置**: `Sources/MachOObjCSection/Util/DyldCacheImageLookup.swift:48`、`:70`、`:105`；`Extension/DyldCacheLoaded+.swift:206`；`Sources/ObjCCodeReferences/ObjCCodeReferenceRecognizer.swift:113`；`ObjectiveCClassIndex.swift:144`
- **问题**: 6 份同构的 10 到 15 行，`withLock` 与手工 `lock/unlock` 两种写法并存。`ObjectiveCClassIndex.swift:155` 是无条件写入（后写者胜），所幸写入的值相同。
- **代价**: 手工那种容易漏 unlock，语义也各写各的。
- **更简单的形状**: 一个泛型 `LazyKeyedCache<Key, Value>`。放在核心 target 的 `Util/` 里两边都能用，前提是先定下 fork 边界规则怎么处理。
- **四问**: 属实；2026-11-06 / 11-19 引入（Mx-Iris）；收益中等；不是刻意保留。

### 同一 target 里两套「由类对象找 `class_ro_t`」

- **位置**: `Sources/ObjCCodeReferences/ObjCInstanceVariableNames.swift:95-104`（手写偏移读裸内存），`Sources/ObjCCodeReferences/ObjectiveCClassIndex.swift:163-168`（经模型读）
- **问题**: 两套实现各扫一遍 `__objc_classlist`。
- **代价**: runtime 改 `class_rw_t` 布局时要改两处，手写的那份不会跟着上游变。
- **四问**: 属实；2026-11-19 引入；手写版是为扫描快 30% 有意保留的（`:15-18`）；建议不修，见文末。

## 重复代码

### `ObjCDump+SemanticString.swift` 里同一组 4 个成员段重复 4 遍

- **位置**: `Sources/ObjCDeclarationRendering/ObjCDump+SemanticString.swift:177-196`、`:213-232`、`:238-257`、`:274-296`
- **重复了什么**: class、protocol 的 `@required`、protocol 的 `@optional`、category 四处，各写一遍 `classProperties` / `properties` / `classMethods` / `methods` 四个 `BlockList`。
- **该合并到哪里**: 同文件一个私有 `@SemanticStringBuilder` helper，参数是这四个数组加 `context`。
- **四问**: 属实；2026-08-10 / 09-30 引入（Mx-Iris）；漏改一处，三种声明的输出就不一致，值得合并；不是刻意保留。

### `ObjCMethodNames.readMethods` 的进程内版与文件版

- **位置**: `Sources/ObjCCodeReferences/ObjCMethodNames.swift:67-107` 与 `:111-151`
- **重复了什么**: 类、metaclass、分类的遍历逐行相同，只在 `imp` 换地址、读 RO data、判断列表归属三处不同。
- **该合并到哪里**: 一个泛型遍历函数，三处差异作为参数从两条路传入，仍满足「经 `asMachOImage` / `asMachOFile` 分两条路读」。
- **四问**: 属实；2026-11-19 引入；`ObjCCodeReferences` 不依赖 `ObjCMetadataSource`，所以没法直接改调现成的泛型入口，合并成本中等；不是刻意保留。

## 死代码

- **`ObjCRuntimeFunctions.consider` 的最后一个分支走不到**：`Sources/ObjCCodeReferences/ObjCCodeReferenceRecognizer.swift:61`。`classArgumentReturn(name)` 只认 `_objc_opt_self`、`_objc_opt_class`，两者都在 `MessageSendEntryPoints.swift:23-24` 的表里，会被前一个分支先接住。
  - 搜过：`rg "_objc_opt_self|_objc_opt_class" Sources`。
  - 来历：2026-11-19 引入（Mx-Iris），建议删。
- **`MachOImageCache.invalidate()` 没有调用**：`Sources/MachOObjCSection/Extension/DyldCacheLoaded+.swift:69`，是 `private` 类的方法。
  - 搜过：`rg "invalidate\(" Sources Tests`。
  - 来历：2026-01-03 引入（Mx-Iris），建议删。
- **上游留下的死代码 5 处**，全部是 p-x9 写的，2024-05 至 2025-11：
  - `Util/FixupResolvable.swift:70`、`:102`、`:180` 三段 `#if false`；
  - `Model/Method/ObjCMethod.swift:64`、`:85` 两段注释掉的 `init(_ pointer:)`；
  - `Extension/LoadCommandsProtocol+.swift:27` 的 internal 属性 `data`、`data64`、`dataConst`、`dataConst64`；
  - internal 的 `isSimulatorIPhone`（`MachORepresentable+.swift:23`）、`fileStartOffset`（`DyldCache+.swift:35`）、`readAllData()`（`_FileIOProtocol+.swift:312`）与没有任何类型遵循的 `protocol ListArray`（`Model/Util/ListArrayKind.swift:20`）；
  - `Sources/MachOObjCSectionC/dummy.c`：target 里已有别的 `.c` 文件。

  每个符号都逐个 `rg -w` 过 `Sources` 与 `Tests`，只命中定义本身。建议不修，见下表。

## 建议不修（用户确认后登记进已裁决清单）

| 发现 | 理由 | 重新判断的条件 |
|------|------|---------------|
| #13 类按含 `swiftClassFlags` 的 `Layout` 多读 4 字节 | 独立文件里读不出文件；进程内要类或 stub 正好贴着未映射页，实际不可达；多读的代价已记在 `SwiftClassFlagsInClassLayout.md` | 找到一个类或 stub 位于映射末尾的真实镜像 |
| `ObjCCodeReferences` 里两套「由类对象找 `class_ro_t`」 | 手写偏移版是为扫描快 30% 有意保留的（`ObjCInstanceVariableNames.swift:15-18`） | runtime 改了 `class_rw_t` / `class_rw_ext_t` 布局，或两者性能差距消失 |
| 上游留下的 5 处死代码 | p-x9 的代码，删了在合并上游时会冲突；没有运行时代价 | 上游自己清理，或 fork 不再合并上游 |

## 下一轮

- 本轮已深审除命令行外的全部模块，下一轮先审改动集，轮转从 `Benchmarks/` 和改动最多的模块开始。`objc-section` 若按 0010 删除就从模块表里移除。
- 没过门槛、留给下一轮的线索，都是 PLAUSIBLE、后果不是崩溃：
  - `DyldCacheImageLookup.swift:52-62`、`:68-86` 把「定位失败」永久缓存。子 cache 文件一时打不开时，相关的方法、属性、协议列表会在这份 cache 的生命周期里静默丢失。
  - `ObjCInterfaceBuilder.swift:235`、`:530` 收集 IMP 时，同名选择子取最后一份，而运行时派发的是第一份（0017 写明「方法仍取第一份」）。属性的 IMP 注释因此可能指错。
  - `swiftClassObject(describedBy:)`（`ObjectiveCClassIndex.swift:112-122`）每次查询都线性扫描全部类，下游会在循环里调。
  - `ObjCDeclaredTypeNames` 只为拿名字就跑一遍完整的 `prepare()`，不过每个镜像只跑一次。
- 结构上没成立、可以再议的：
  - 手写 `NSLock` 的 5 处要换成 `@Mutex`，得先给核心 target 与 `ObjCCodeReferences` 加 FrameworkToolbox 依赖；标准库的 `Mutex` 要 macOS 15，用不上。
  - `OwnerAttachedValues` 与 `FileHandleHolder` 近乎重复，但两者锁的可重入性不同。

## 处理结果

体检之后，用户决定修 #1–#7、把「建议不修」三项登记进已裁决清单、把核心 target 里的 fork 文件补登记为例外。

| 发现 | 结果 | 复现测试（修复前失败、修复后通过） |
|------|------|------------------------------------|
| #1 查找表与 `MachOFile` 互相持有 | 已修：表里只存镜像路径与偏移，命中时现造 `MachOFile`，见 [dyld cache 镜像查找表只存值](../../Internal/DyldCacheImageLookupLifetime.md) | `DyldCacheImageLookupLifetimeTests`：按地址、按 header 序号查过的 cache 都被释放 |
| #2 超类链成环 | 已修：按类名防环 | `MalformedInputTests.superclassLoopEnds`、`superclassLoopListsEachClassOnce` |
| #3 文件读取 `try!` | 已修：读取辅助函数不再 `try!`，约 30 处调用点改成判空 | `MalformedInputTests.overlongMethodListReadsAsNoMethods`、`overlongMethodListSectionReadsAsNothing` |
| #4 `readString` 不查范围 | 已修：只在映射内找结尾 | `MalformedInputTests.nameBeyondTheFileReadsAsNoName`（前提：`damagedNamePointsPastTheFile`） |
| #5 方法表 `preconditionFailure()` | 已修：结束遍历 | `MalformedInputTests.mismatchedEntrySizeEndsTheWalk` |
| #6 类型名区间崩溃 | 已修 | `ObjectTypeNameRenderingTests.misorderedAngleBracketsDoNotTrap`、`misorderedAngleBracketsPrintAsAClassName` |
| #7 `unsigned char` 渲染成 `BOOL` | 已修 | `ByteIvarRenderingTests` |
| #8、#9 | 未修，留待之后决定 | — |
| #10、#12 | 仍待确认 | — |
| #11 打开映射文件用 `try!` | 已修（2026-12-09）：文件描述符耗尽时 `swift-section interface` 真的崩了。这几处另开的映射连同 `try!` 一起删掉，读字节改走 MachOKit 的映射，见[读字节只走 MachOKit 的映射](../../Internal/ReadingThroughMachOKitMapping.md) | `SharedFileMappingTests`：读宿主 cache 的十个框架、读一个独立文件，都不再多开描述符 |
| #13 | 已裁决不修，见[已裁决清单](../../Internal/CodeReviewAdjudications.md) | — |

#3–#5 改的是上游代码，已在 [例外清单](../../Internal/ObjCMetadataSourceGenericization.md) 登记，规则写进了 [读损坏的二进制不崩溃、不卡死](../../Internal/DamagedBinaryReading.md)。

### 修复时新发现：类带两个以上协议时，首尾协议名各少一个字符

- **位置**: `Sources/ObjCDeclarationRendering/ObjCDump+SemanticString.swift`（`.object` 的「类名带协议」分支，与 #6 同一段）
- **判定**: CONFIRMED，已随 #6 一起修
- **失败场景**: 类型编码 `@"NSObject<NSCopying><NSCoding>"` 渲染成 `NSObject<SCopying, NSCodin> *`。这段从 `id<…>` 分支照搬了「首项去掉 `<`、末项去掉 `>`」的处理，但这里切出来的协议串已经不含外层尖括号，于是砍掉的是协议名本身的字符。只带一个协议的类型走另一个分支，不受影响。
- **能复现吗**: 能，`ObjectTypeNameRenderingTests.classWithSeveralProtocols` 修复前失败。
- **新的还是旧的**: 引入于 `85d71f6`（Mx-Iris，2026-08-10，渲染层从 RuntimeViewer 下沉时带来），早已存在，在 `origin/main` 上。
- **值不值得修**: 修，所有「类名 + 两个以上协议」类型的 ivar、属性、参数都渲染错，属于主流程结果错误。
- **以前修过吗**: 没有。RuntimeViewer `main` 上的 `RuntimeViewerCore/Utils/ObjCDump+SemanticString.swift` 还留着同一段代码（未复核那边是否仍在用）。
