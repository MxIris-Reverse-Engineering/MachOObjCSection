# ObjC 渲染层与索引层的实现说明

- **对应提案**: [0001](../Evolutions/0001-objc-rendering-and-indexing-downstreaming.md)
- **后续订正**: [0005](../Evolutions/0005-adopt-frameworktoolbox-utilities.md) 推翻了 0001 关于
  Linux 与 FrameworkToolbox 的两条判断，本文相应两节已更新
- **最后更新**: 2026-12-26

这份文档记录 0001 落地过程中那些**从代码本身看不出来**的决策：为什么某条看起来更简单的路走不通，
以及哪些地方与提案的设想不一致。提案是决策快照，保持原貌；实际实现的偏差记在这里。

## 分层与依赖方向

```
MachOObjCSection          纯解析，未改动
        ↑
ObjCDeclarationRendering  ObjC*Info → SemanticString；ObjCGenerationOptions 也在这一层
        ↑
ObjCIndexing              索引；继承/遵守关系经事件广播（见 0003），点名要才另建关系表；记录里留直接关系的名字
        ↑
ObjCInterface             strip 过滤 + 渲染编排入口
```

### 为什么 `ObjCGenerationOptions` 在渲染层，而不是提案说的 `ObjCInterface`

提案把 `ObjCGenerationOptions` 归到第 6 步的 `ObjCInterface`。实际落地时发现这会**依赖倒挂**：

十个开关里有四个是「加注释」类（`addIvarOffsetComments`、`addPropertyAttributesComments`、
`addMethodIMPAddressComments`、`addPropertyAccessorAddressComments`），它们是在**渲染时**读取的
（`ObjCRenderingContext.options`），也就是说渲染层必须能看见这个类型。而依赖方向是
`ObjCInterface → ObjCDeclarationRendering`，把它放在 `ObjCInterface` 会让底层反过来依赖上层。

因此 `ObjCGenerationOptions` 落在 `ObjCDeclarationRendering`。`ObjCInterface` 仍然是唯一
**执行** strip 那六个开关的地方 —— 类型的归属和职责的归属在这里是分开的。

### 具体 transformer 最终不在 `swift-semantic-string` 里

提案的方案是把整个 `OutputTransformer` 并进 `swift-semantic-string`。落地后调整为：
**那个包只留 `Transformer` 命名空间和 `Module` 协议，具体模块跟着各自的领域走。**

| 模块 | 归属 |
|---|---|
| `SwiftFieldOffset` / `SwiftVTableOffset` / `SwiftMemberAddress` / `SwiftTypeLayout` / `SwiftEnumLayout` / `SwiftConfiguration` | MachOSwiftSection 的 `SwiftOutputTransformer` |
| `CType` / `ObjCIvarOffset` / `ObjCConfiguration` | MachOObjCSection 的 `ObjCOutputTransformer` |
| 聚合 `Configuration` | RuntimeViewerCore |

理由正是提案自己用来否决「并进 `Semantic` target」的那一条：`bitsNeededForTag`、
`payloadRegionBytesHex` 这些 token 名字带着强烈的领域语义。提案当时只把它推到「不进
`Semantic`，但仍在同一个仓库」，现在推到底 —— 一个通用字符串包不该携带任何一方的词汇表。

**为什么命名空间还留在通用包里**：如果两边各自定义 `public enum Transformer`，RuntimeViewer
同时 import 两侧时 `Transformer.CType` 就会歧义，必须写成 `ObjCOutputTransformer.Transformer.CType`。
留一个 51 行的共享骨架，两边都 `extension Transformer`，调用点一个字都不用改。

聚合 `Configuration` 落在 RuntimeViewerCore，是因为它是唯一横跨两半的类型，而查证下来
它的使用者（settings 持久化、导出元数据、`ContentTextViewModel`）**全部**在 RuntimeViewer。

### 为什么渲染层不直接依赖 `OutputTransformer`

`ObjCRenderingContext` 接的是两个「纯数据」而不是两个 transformer 对象：

```swift
public var cTypeReplacements: [ObjCPrimitiveTypePattern: String]
public var ivarOffsetCommentBuilder: (@Sendable (Int) -> String)?
```

看起来更简单的做法是直接吃 `Transformer.CType` 和 `Transformer.ObjCIvarOffset`，省掉
`ObjCPrimitiveTypePattern` 这个与 `Transformer.CType.Pattern` 同形的枚举。不这么做的理由：

**渲染只需要「查一张替换表」和「拿一个字符串」，不需要知道那张表是怎么来的。** 让渲染层依赖
`OutputTransformer`，等于强迫每个只想拿一段 `@interface` 的库使用者一并拉进一个模板引擎，
并去理解 token 占位符这套机制。转换的成本只在调用点一次 `reduce`（见
`RuntimeObjCSection.interface(for:using:transformer:)`），由**用了**模板的那一方承担，这是对的。

`ObjCPrimitiveTypePattern` 与 `Transformer.CType.Pattern` 的 `rawValue` 保持一致，
调用点按 `rawValue` 转换即可。**两边的 case 必须同步增删**，这是这个决策唯一的持续成本。

## Linux 支持：真正的障碍是什么

提案判断「3 处 `@AssociatedObject` 底层是 `objc_setAssociatedObject`，Linux 不可用」，
据此要求把它们换成 `WeakKeyStrongValueMap` 思路的实现。**这个判断是错的，实现时已撤销。**

- `p-x9/AssociatedObject` 的 `Package.swift` 对 `.linux/.openbsd/.windows/.android`
  条件依赖 `swift-object-association`，`functions.swift` 里有
  `#if canImport(ObjectiveC) … #elseif canImport(ObjectAssociation)` 的分支；
- 它的 C 部分 `AssociatedObjectC` 只用 `__builtin_return_address(0)` 生成 key，
  带 GCC / MSVC / wasm 分支，平台无关。

三处 `@AssociatedObject` 因此**原样保留**，`MachOKitExtensions` 的源码零改动。

真正挡住 Linux 的是 **`FoundationToolbox`**（`Mx-Iris/FrameworkToolbox`）：它的 `platforms`
只列 Apple 平台，且 `String.lastPathComponent` 之类是走 `NSString` 桥接实现的。
`MachOKitExtensions` 只用到它三处小东西，全部改写成标准库调用：

| 原写法 | 改后 | 位置 |
|---|---|---|
| `ptr.bitPattern.int` | `Int(bitPattern: ptr)` | `MachORepresentableWithCache.swift`、`LocatableLayoutWrapper.swift` |
| `box.bitPattern.uint.uint64` | `UInt64(UInt(bitPattern: self))` | `MachORepresentableWithCache+.swift` |
| `imagePath.lastPathComponent.deletingPathExtension` | `URL(fileURLWithPath:).deletingPathExtension().lastPathComponent` | `DyldCache+.swift` |

**注意这两组语义不同**，改写时必须分辨：`FrameworkToolbox` 里 `.box.int` 是**值转换**
（`Int.init(_:)`，溢出会 trap），`.box.bitPattern.int` 是**位模式转换**
（`Int.init(bitPattern:)`）。上表全部属于后者。

### 订正（0005）：这个改写没有保住 Linux

上面这段推理是对的，**结论是错的** —— 同一个 `FoundationToolbox` 从另一条边进来了：

```
MachOObjCSection ──> ObjCDump ──> ObjCTypeDecodeKit ──> FoundationToolbox
```

`swift-objc-dump` 自 `cab0d68`（2026-01-03）起就依赖它，也就是说 0001 落地时这条边已经存在。
`FoundationToolbox` 的 Keychain 三个文件无条件 `import Security`，所以**本库在 Linux 上从
0001 之前就构建不过**，把 `MachOKitExtensions` 里那三处改写成标准库并没有保住任何东西。

改写本身**保留不回退** —— 标准库调用等价且更直接，少一个依赖也不是坏事。要恢复 Linux，
前置条件是让 `swift-objc-dump` 摘掉 `FoundationToolbox`，那是另一个仓库的事。

这次核对漏掉 `ObjCDump` 这条边的教训：**判断一个依赖在不在图里，看 `Package.resolved`，
不要只顺着自己直接声明的那几条边推**。`frameworktoolbox` 在那份文件里一直躺着。

没有在**不加同名 public 扩展**上让步：曾考虑在 `MachOKitExtensions` 里补一套同形的
`String.lastPathComponent` / `UnsafeRawPointer.bitPattern`，让源码一行不改。放弃了 ——
MachOSwiftSection 同时 import `MachOKitExtensions` 和 `FoundationToolbox`，同名 public 扩展会产生歧义。

### 抽包的连带代价

`MachOKitExtensions` 从 MachOSwiftSection 的内部 target 变成外部包后，出现了两类新问题：

1. **一处源码不再能隐式拿到 `FoundationToolbox`**。
   `MachOReading/Readable/UnsafeRawPointer+Readable.swift` 用了 `box.bitPattern.int`
   却没有 `import FoundationToolbox` —— 此前靠同包 target 之间的传递可见性才编译得过。
   已补上显式 import。提案说的「MachOSwiftSection 源码零改动」在这一处不成立。
2. **retroactive conformance 警告**。`MachONamespacing` 现在是外部协议，
   `extension FileHandle: MachONamespacing {}` 之类会警告
   「this will not behave correctly if the owners of Foundation introduce this conformance」。
   加 `@retroactive` 即可消除，本轮未做（不影响构建，且属于 MachOSwiftSection 的清理）。

## `ObjCIndexing` 的锁

**现状（0005 之后）**：索引器的存储直接用 `FrameworkToolbox` 的 `@Mutex` 宏，
`ObjCIndexing` 依赖 `SwiftStdlibToolbox`。2026-12-09 起是八个：struct、union、导出状态、export index，
以及类、补充类、协议、category 各一张记录表（见[索引只留记录，成员打印时才解析](#索引只留记录成员打印时才解析)）；后来又加了几个，2026-12-26 加的是关系表。

```swift
@Mutex
private var classRecords: [String: ObjCClassRecord] = [:]
```

0001 当初判断这个宏「Apple-only 而本包支持 Linux」，自封了一份 `NSLock` 版
`Internal/Mutex.swift`。**两条理由都不成立**，见上一节的订正与 0005。

选宏而不是继续手写「盒子 + 计算属性」，关键在宏多生成一个 `_modify`：

```swift
_modify {
    let valuePointer = _classes._unsafeLock()
    defer { _classes._unsafeUnlock() }
    yield &valuePointer.pointee
}
```

只有 get/set 的版本里，`classRecords[name] = record` 会展开成 get → 改副本 → set，两次独立取锁，
中间敞开；有了 `_modify` 就是一次持锁的读-改-写。今天走查是单线程的所以看不出差别，
但索引器是 `@unchecked Sendable` 且并行化写在 `eventHandler` 的文档里。

**代价是 `os_unfair_lock` 不可重入**：`_modify` 的 `yield` 期间锁持着，此时再访问同一个属性
会死锁（旧的 get/set 版本只会读到旧值）。现在每处访问都是「取一个 key / 写一个 key」的直筒
形状，没有嵌套 —— 加访问点时要守住这条。

顺带订正 0001 的一句话：它说这个双份形状不能简化，因为有些地方直接 `_classes.withLock { … }`
做读-改-写。**那些调用点是关系反向表，0003 已经整体移出本库**，现在每个存储只被它自己的
访问器用到。

### 落地时撞到的一个坑

`SwiftStdlibToolbox` 的 `Mutex` 与本地 `Internal/Mutex.swift` 同名，而**同模块内的类型优先于
导入的类型**。所以只加 `import` 不删本地文件时，宏展开里的 `Mutex` 仍解析到本地那个
`final class`，报的错是

```
value of type 'Mutex<...>' has no member '_unsafeLock'
```

—— 看起来像宏坏了，实际是名字撞了。**先删本地文件，再改用宏**。

## 事件通道：两条合并成一条

RuntimeViewer 原来有两条并行通道：`AsyncThrowingStream` 的进度 continuation，
和一个 `RuntimeObjCInterfaceEvents.Handler` 关系事件回调。两者都由同一趟
`__objc_classlist` 遍历驱动，调用方要同时接两个东西并自己保持同步。

现在统一为 `ObjCIndexingEvent` 一条：`.progress` 加三个关系 case。

RuntimeViewer 侧在 `RuntimeObjCSection.makeEventHandler(forwardingTo:)` 里把 `.progress`
适配回 `RuntimeObjectsLoadingEvent`。

> **本节关于关系事件的结论已被 [0003](../Evolutions/0003-objc-relationship-tables-return-to-application.md) 推翻。**
> 这里原本写的是「关系事件不需要转发 —— 它们的结果已经落在索引器自己的反向表里，
> `RuntimeRelationshipsResolver` 直接查表」。0003 把反向表移出了本库：索引器不再存任何关系，
> 三个关系事件成了关系数据**唯一**的出口，消费者必须转发并自行建表。没装 handler 的索引器
> 不保留任何继承 / 遵守信息，且完全静默。
>
> 连带的另一处反转：当时的合并把两条通道并成一条是为了让调用方少接一个东西；0003 之后
> handler 从「可选的观察者」变成了「必需的数据通道」，`eventHandler` 传 `nil` 不再是
> 「不关心进度」，而是「放弃关系数据」。
>
> 2026-12-26 起又有第二个出口：创建时传 `recordsRelationships: true` 的索引器留下一张 `ObjCRelationshipTable`，要关系数据不必再装 handler，见下文[关系表：点名要才建](#关系表点名要才建)。

phase 名去掉了 `ObjC` 前缀（`.indexingObjCSubclasses` → `.indexingSubclasses`）：库只索引 ObjC，
不必再限定；而 RuntimeViewer 的 `RuntimeObjectsLoadingProgress.Phase` 横跨 ObjC 与 Swift 两半，
保留前缀才不歧义。映射表在 `Core/ObjCIndexingEvent+LoadingProgress.swift`。

## 关系表：点名要才建

`ObjCRelationshipTable`（`Sources/ObjCIndexing/ObjCRelationshipTable.swift`）存一个镜像的继承、采纳与协议细化关系，正反两个方向都能查。它出自 MachOSwiftSection 的提案 [0126](https://github.com/MxIris-Reverse-Engineering/MachOSwiftSection/blob/next/Documentations/Evolutions/0126-type-relationship-queries.md)：跨镜像、跨 ObjC 与 Swift 的关系查询原来只有 RuntimeViewer 有，下沉到库里只留一份实现，ObjC 的单镜像事实归本库。

[0003](../Evolutions/0003-objc-relationship-tables-return-to-application.md) 当初把反向表移出去，理由有两条，新表都避开了：

- **所有调用方都要付钱。** 现在由 `recordsRelationships` 决定，默认关闭，`relationshipTable` 是 `nil`，`prepare()` 不多做任何事。
- **跨镜像的聚合没人读、又没有注销操作，造成内存泄漏。** 本库不再提供聚合。表是值类型，只有名字，不引用索引器或镜像；把几张表合起来是上一层的事。

几条从代码里看不出来的选择：

- **在走查时记，不从记录事后重建。** 记录存在字典里，迭代顺序每个进程不同；category 的记录以唯一名为键，同名的会互相覆盖。走查时按 `__objc_classlist` 的顺序记，结果才稳定，也与事件流折叠出来的一致。
- **与事件流并存。** 事件还承担进度汇报，也有下游在用，保持原样；同一趟走查既发事件又填表。`ObjCRelationshipTableTests` 拿 AppKit 核对过两者逐条相同。
- **同一个类可能在采纳者里出现两次**：类内声明一次、category 又加一次，而两条的 `isSwiftStable` 不同。category 所在镜像解析不到目标类时记 `false`，留着两条让调用方自己判断，三个字段全同的才合并。
- **category 加的协议按类名另存一份**（`categoryAdoptedProtocolNames(ofClassNamed:)`，有哪些类见 `categoryAdopterNames`），不并进类自己的 `adoptedProtocolNames(ofClassNamed:)`：后者与 `ObjCClassRecord` 逐条相同，而且类可以是别的镜像的，本镜像没有它的 class object。链接器把同一镜像里的 category 并进类，所以在系统镜像里查到的多半是加在别的镜像的类上的。单独的文件里，别的镜像的 Swift 类以 category 绑定的符号（`_$s…CN`）出现，两个方向一样。
- **category 按类名另列**（2026-12-29 起）：`categorizedClassNames` 是本镜像的 category 扩展了的类，`categoryNames(ofClassNamed:)` 给出某个类的 category 唯一名，都按 `__objc_catlist` 的顺序。宿主列一个镜像的类型时靠它把 category 挂到类下面；没有采纳任何协议的 category 只在这里出现，`categoryAdopterNames` 里没有。
- **越过镜像的父类链按父类共用。** 只有父类不在本镜像的类才需要，每个这样的父类读一次链，几十个同父类的子类共用一份。

## 索引只留记录，成员打印时才解析

2026-12-09 起（RuntimeViewer 提案 `0127-index-memory-slimming`「索引瘦身」，提案放在 RuntimeViewer 仓库的
`Documentations/Evolutions/`），索引器不再为每个类常驻完整的 `ObjCClassInfo`（全部方法、属性、ivar、递归展开的
协议，连同整条父类链），协议与 category 也不再常驻 info。原来的 `ObjCClassGroup`、`ObjCProtocolGroup`、
`ObjCCategoryGroup`、`ObjCSuppliedClassGroup` 与返回它们的 `classGroup(forName:)` 等四个查询已删除。

**prepare 之后只留记录。** 类记 `ObjCClassRecord`（名字、class object、父类名、采纳的协议名、`isSwiftStable`），
协议记 `ObjCProtocolRecord`，category 记 `ObjCCategoryRecord`（唯一名、目标类名、协议名），补充类记
`ObjCSuppliedClassRecord`（另带 `ivarNamesWithUnknownOffset`，打印补充类要用，按需解析带不出来）。struct / union
表、导出状态与 export index 照旧。`prepare()` 仍然逐个用 `.recursive` 完整解析一次，从结果里按原来的顺序算出
关系事件、struct / union 与导出状态，然后丢掉 info。它只解析类自身（私有的 `ownInfo(of:)`）：struct 收集只读类
自身的成员，关系只要父类名，所以 prepare 不再走父类链，峰值从「整个镜像的全部 info」降到「一个类」。补充类的
记录在第一遍读取时就建好。

**打印时按需解析。** `classInfoChain(forName:in:)`、`suppliedClassInfoChain(forName:in:)`、`protocolInfo(forName:in:)`、
`categoryInfo(forName:in:)` 用 prepare 的同一套 `.recursive` 解析加 `objcSuperClass(of:)` 逐跳，结果与原来
`prepare()` 存下的相同：落地时 `ObjCOnDemandResolutionTests` 对 Foundation、AppKit、CoreData 逐类比对过；现在的套件改为
与直接读元数据源的结果比，镜像模式只比链上没有 Swift 类的类，Swift 类在磁盘 dyld cache 的 Foundation（文件模式）上比，
因为运行时可能在两次读之间改写它们（见下文「打印那一刻的运行时状态」）。
`superclassNames(ofClassNamed:)` 只沿父类指针读名字、不解析成员，类自己排第一，供继承链与关系用。
`ObjCInterfaceBuilder` 的六个打印方法与 `ObjCAPISnapshotBuilder` 都改走这几个入口；`ObjCDeclaredTypeNames`
只读记录。按需解析只读 `machO` 与记录、不写索引器，所以「prepare 之后只读」仍然成立，任意多个任务可以同时解析。

**批量打印用一次性的 `ObjCResolutionSession`。** 一个镜像里成百上千个类都要解析 `NSObject`、`NSView` 这些父类，
每次现解析就重复了。调用方为一批打印建一个会话、传给每次调用，会话按「镜像身份 + 记录」缓存父类与协议的完整
信息，会话释放即全部释放。几处在代码里看不出来的取舍：

- **索引器自己不留缓存。** 交互打开一个类连父类链只要几毫秒，常驻缓存省下的那点时间换回的正是这次要省的内存。
  会话的寿命完全由调用方决定：`ObjCAPISnapshotBuilder.module()` 整轮一个，RuntimeViewer 每次建语料一个，
  `swift-section objc dump` 一次命令一个；只打印一个声明的入口不建。
- **会话只缓存父类与协议，不缓存类自身。** 一轮里每个类只打印一次，留下类自身就等于在批次期间装着整个镜像的
  info。`categoryInfo` 收会话参数但不缓存，理由相同。
- **键里带镜像身份。** 父类可以在别的镜像里，记录偏移在每个镜像里的原点不同。加载的镜像用 header 地址，文件用
  路径加两个 header 偏移；补充类用「索引器加名字」，因为几个补充类可以共用一个 `class_ro_t`，按偏移分不开。
  不认识的镜像类型不缓存，每次现解析。
- **锁用 `NSLock`**（与 `OwnerAttachedValues` 相同），不用 `Synchronization.Mutex`：后者要 macOS 15，本库的部署
  目标更低。解析在锁外做，写回时已有值就用已有的，并发重复解析只浪费一点时间。

**image 模式下读到的是打印那一刻的运行时状态。** Swift 运行时第一次初始化布局要到运行时才定的 Swift 类时，会就地
改写它的 `class_ro_t`，ivar 列表与偏移随之改变（Foundation 的 `__JSONDecoder` 用过之前有三个偏移为 0 的 ivar，用过
之后剩两个带真实偏移的）。原来头文件反映的是 `prepare()` 恰好跑的那一刻，现在反映的是打印那一刻：偏移更接近真实，
但同一进程里前后两次打印这类类可能不同。会话里先写入的那份超类胜出；类自身不进会话、每次现读，所以一轮里运行时后来才改写的超类，在子类的打印里仍是先前
那份，单独打印它时却是改写后的，一轮内部也不保证处处一致（`RuntimeLaidOutClassTests.sessionKeepsTheSuperclassAsItFirstReadIt`
钉住这一点）。读磁盘文件的
file 模式不受影响。要在索引时冻结这些类，就得另存它们的 ivar，吃回一部分省下的内存，所以没有这样做。三条原本
「同一镜像打印两遍相同」的确定性测试因此改读磁盘 dyld cache 里的 Foundation（`ObjCInterfaceTests.FileFixture`），
`RuntimeLaidOutClassTests` 钉住新语义。读不出类型或偏移的 ivar 整条丢掉（`ObjCIvarProtocol.info(in: MachOImage)`），
被改写过的类因此可能少 ivar；这在改动前就是如此（类若在 `prepare()` 之前已被初始化），不是这次引入的。

**数组按元素数分配。** `Support/ObjCDump.swift` 里建方法、属性、ivar、协议数组的地方改用两个按元素数分配的辅助，
按需解析出来的临时值与会话里的缓存都小一些；这改了核心 target 里的上游代码，例外登记在
[泛型化到 MachOFile 的实现说明](ObjCMetadataSourceGenericization.md#为什么-shim-协议不放进核心-target)。

**实测**（RuntimeViewer 的验收，Ultra，Release）：TextEdit 往下 5 层依赖、457 个镜像全部保留索引时，引擎进程结束时的
常驻量从约 364 MB 降到约 227 MB（这个数字也含同一提案在 MachOSwiftSection 一侧的收紧）。AppKit 的语料构建（整轮
一个会话）多约 5%；经 RuntimeViewer 引擎打开一个类，p50 从约 0.45 ms 升到约 1.1 ms；不建会话、逐个打印全部 ObjC
声明的总耗时多约 75%，每个类都重新解析整条父类链。

## 成员列表与成员标记用同一套键

2026-12-29 起（MachOSwiftSection 提案 `member-addresses-and-type-interface`）。`ObjCInterfaceIndexer` 的 `members(ofClassNamed:)`、`members(ofProtocolNamed:)`、`members(ofCategoryNamed:)` 列出一个声明自己的方法与属性，带实现地址；`ObjCInterfaceBuilder(marksMembers: true)` 则把头文件里每个成员的文本包进一个 `objcMember.<键>` 区域。两边的键由 `ObjCMemberIdentifierNumbering`（`Sources/ObjCDeclarationRendering/ObjCMemberIdentifier.swift`）一处算出，所以能互查。

几处从代码里看不出来的选择：

- **只解析声明自己。** 成员列表用 `.headerDump`（协议用 `.directProtocolNames`）解析，不展开父类与协议，比打印便宜；父类的成员不在里面。
- **地址与接口里 IMP 注释的一样。** 都经 `resolvedAddress(ofImplementation:)` 与 `ObjCPropertyInfo` 的 accessor selector，差一处就会出现「注释里有、列表里没有」。`ObjCInterfaceMemberAddressTests` 拿 AppKit 的每个类与 category 逐条核对。
- **同一个 selector 出现两次时，第二条的键带 ` #2`。** 链接器把 category 并进同镜像的类，两边都实现的方法在 method list 里就有两条，运行时只调其中一条，头文件两条都印。编号按元数据顺序，打印时在过滤之后算。现有的隐藏选项都按名字整组去掉，所以键不会错位；以后若加一个只去掉同名两条之一的选项，要改成过滤之前编号。
- **区域种类叫 `objcMember(_:)`，不叫 `member(_:)`。** MachOSwiftSection 给 Swift 成员的区域用后一个名字，同时 import 两个库的宿主写 `.member(…)` 会有歧义。
- **实例变量只有区域、没有列表项**：它没有代码。键是 `@ivar [类名 变量名]`。

## 结构体定义的字段名从哪来

2026-12-15 起（RuntimeViewer 提案「ObjC 结构体从整个 shared cache 借字段名」，提案放在 RuntimeViewer 仓库的
`Documentations/Evolutions/`），打印列出的结构体与联合体时可以从别处借字段名。

**列出的定义从哪来，没变。** `prepare()` 的 `setObjCType` 记下本镜像实例变量、方法与属性的类型里出现的顶层结构体和
联合体，同一 tag 留有名字字段最多的那份，全是位域的不记，不递归进字段、数组元素与指针。方法与属性的编码不带字段名，
所以只在方法签名里出现的定义字段全没名字，`CStructOrUnion.semanticString` 按位置打印成 `x<序号>`。

**名字从哪借。** 两个 `ObjCFieldNameIndex`（`Sources/ObjCIndexing/ObjCFieldNameIndex.swift`，收集、布局判等与歧义规则
都在那个类型的文档注释里）：

- **`ownFieldNameIndex`**：`prepare()` 在 `setObjCType` 处理实例变量的同一处，把已经解码好的类型交给
  `harvestInstanceVariable(type:)`，列表里的类与补充类都收，不再读一遍镜像；方法、属性、category 不收。它递归进字段、
  数组元素与指针，所以 `CGRect` 实例变量里嵌着的 `CGPoint` 也有了名字。与其余存储一样是 `@Mutex`，在 `prepare()` 结束时
  整体写入。
- **调用方交来的**：`ObjCInterfaceBuilder.init(indexer:machO:fieldNameIndex:marksCommentStructure:)` 存下，
  `structInterface` / `unionInterface` 传给索引器的 `structSemanticString` / `unionSemanticString`。

**何时借。** 只在打印时（`CStructOrUnion.namingFields(isStruct:from:)`）：定义至少有一个字段没名字，就按 `ownFieldNameIndex`、
交来的结果的顺序问 `namedFields(for:)`，第一个给出答案的整份字段替换；都没有就原样打印。

**何时不借。**

- 所有字段都已有名字：不问任何收集结果，哪怕别处的名字不同。
- 收集结果里同一 tag 与布局有两套以上字段名，或只有布局不同的同名定义：`namedFields(for:)` 返回 `nil`，照旧打印 `x0`。
- 内联展开的结构体（类、协议声明里没单独列出的）不经这里，不变。

**为什么只改打印、不改 `structs` / `unions`。** 这两张表喂 `structNames`、`containsStruct(named:)`（决定内联展开还是只写
名字）、`ObjCAPISnapshotBuilder` 与 diff。快照与 diff 比较的是编码本身，借来的名字会制造与二进制无关的差异；列出的定义
集合也必须不变，宿主的侧栏、语料按它列对象。所以借名只发生在 `structSemanticString` / `unionSemanticString` 里，存储原样。

**为什么本镜像优先。** 本镜像的名字出自同一个二进制，与它自己的编码一定相符；外来结果是别的镜像的说法，只在本镜像
说不出时补上。合并头文件（`ObjCEvolutionInterfaceBuilder`）直接调索引器、不传外来结果，因此只多出本镜像嵌套定义带来的
名字，不随收集范围变化。

## C++ 记录的判定与只打印成员

2026-12-17 起（RuntimeViewer 提案「ObjC 类型编码里的 C++ 类型并入 C++ 分组」，`cplusplus-records-from-objc-encodings`，
提案放在 RuntimeViewer 仓库的 `Documentations/Evolutions/`），索引器能说出哪些列出的结构体与联合体是 C++ 类，并能只打印
它们花括号之间的字段。RuntimeViewer 据此把这些记录从 C 分组移进 C++ 分组，在 C++ 类的页面上打印数据成员。

**判定规则。** `ObjCType.namesCPlusPlusRecord`（`Sources/ObjCIndexing/ObjCType+CPlusPlusRecord.swift`）递归地看一个类型：

- `.struct` / `.union`：tag 含 `<`，或任一字段满足 `ObjCField.namesCPlusPlusRecord`（字段名以 `_vptr$` 开头，或字段类型
  满足本规则）；
- `.pointer` / `.array` / `.modified`：看所指、元素或被修饰的类型；
- 其余类型：假。

`CStructOrUnion.namesCPlusPlusRecord` 对一份定义做同样的判断。`prepare()` 的 `setObjCType` 在写入 `structs` / `unions` 的
同一处，把判为 C++ 的名字记进 `cPlusPlusStructNames` / `cPlusPlusUnionNames` 两个 `@Mutex` 集合，`isCPlusPlusStruct(named:)`
/ `isCPlusPlusUnion(named:)` 只查集合。

**为什么这两样就够、而且不会误判。** 两样都出自 clang 的 `lib/AST/ASTContext.cpp`（本机 `/Volumes/SwiftProjects/swift-project/llvm-project`，
`swift-6.4.3-RELEASE`）：

- `getObjCEncodingForTypeImpl` 的 `Type::Record` 分支先写 tag，记录是 `ClassTemplateSpecializationDecl` 时紧接着用
  `printTemplateArgumentList` 写出模板参数，tag 里于是有 `<…>`。C 的标识符里不可能有 `<`。
- `getObjCEncodingForStructureImpl` 给有虚函数、且偏移 0 处没有基类或字段的类（没有主基类的动态类）先写虚表指针：
  带字段名编码时（`FD` 非空，即实例变量与它们里面的字段）写 `"_vptr$<类名>"^^?`，否则只写 `^^?`。有主基类的派生类，
  基类按非虚部分原地展开、不带花括号，基类的 `_vptr$` 字段就成了派生类自己的字段，同一条规则认得出。这个名字是 clang 合成的；
  C 源码要写出它，得借 `$` 标识符扩展（clang 在 Apple 平台默认开着）特意这样起名，不予考虑。
- 对象类型 `@"<Protocol>"` 里的尖括号是协议列表，不在 tag 里，不算。

**判定只有单向的意义。** 没有虚函数、不是模板实例的 C++ 类与 C 结构体的编码完全相同；方法与属性的编码不带字段名，
虚表指针也就看不出来。所以 `false` 不说明是 C，RuntimeViewer 另用「与本镜像的 C++ 类同名」补充判定。曾考虑按 libc++
的字段名（`__begin_`、`__r_`）判，没有采用：C 也能这样起名，不算证据。

**为什么每份拼写都判、而不只判留下打印的那份。** 同一 tag 在不同编码里可能写得详略不同，`prepare()` 只留有名字字段最多的
一份。判定放在选留之前，任何一份显示是 C++ 就记下，免得被一份不展开模板字段的拼写挡住。全是位域的拼写（含空字段的
`{Foo=}`）本来就不列出，也不判。

**为什么只加查询、不改列表。** `structs` / `unions` 喂 `structNames`、`containsStruct(named:)`、`ObjCAPISnapshotBuilder` 与
diff；把 C++ 记录移出去会改变 API 快照与 `swift-section objc dump` 的输出，也会让依赖 `containsStruct(named:)` 决定内联
展开还是只写名字的打印换了样子。分组是宿主的事，库只回答问题。

**只打印成员。** `CStructOrUnion` 把花括号之间的部分抽成 `membersSemanticString(context:)`（就是原来那个
`MemberList(level: 1)`），`semanticString(isStruct:context:)` 改为在 `Joined` 里调用它，前缀 ` {`、后缀 `Indent(level: 0)` 与
`}` 都没动，所以完整定义的原子序列逐个不变。新 API 与完整定义走同一条路：

- 索引器的 `structMembersSemanticString` / `unionMembersSemanticString` 与 `structSemanticString` / `unionSemanticString`
  一样先 `namingFields(isStruct:from:)` 借名（本镜像的 `ownFieldNameIndex` 优先，再看调用方交来的），再打印成员；
- builder 的 `structMembers` / `unionMembers` 与 `structInterface` / `unionInterface` 用同一个 `makeContext`（C 类型替换、
  ivar 偏移注释、哪些嵌套定义内联展开），并传同一个 `fieldNameIndex`。

因此 `"struct <名字> {" + 成员 + "}"` 恒等于完整定义，宿主在 C++ 类里打印的数据成员与它在 C 结构体页面上看到的逐行一致。

**验证。** `Tests/ObjCIndexingTests/CPlusPlusRecordTests.swift` 用手造类型覆盖判定规则，并核对本机 AppSupportUI 判为 C++
的 7 个结构体；`Tests/ObjCInterfaceTests/RecordMembersRenderingTests.swift` 在本机 cache 的 QuartzCore、Foundation、
SpriteKit 上逐个核对每个结构体与联合体的成员与完整定义（含借名之后），并钉住几份完整定义的原文。完整定义的输出不变，
另用 `PrintOutputSnapshotTests` 在改动前后各写一次 `structs-and-unions.txt` 逐字节比较。

## 已知遗留：setter 选择器少一个冒号

`ObjCInterfaceBuilder` 里 `stripSynthesizedMethods` 收集要剥掉的 setter 时用的是：

```swift
let setterName = property.customSetter ?? "set" + propertyName.uppercasedFirst   // 无冒号
```

而渲染层查 IMP 地址时用的是：

```swift
let setterName = customSetter ?? "set\(name.uppercasedFirst):"                    // 有冒号
```

真实的 ObjC 选择器是 `setFoo:`（有冒号），所以 **strip 那一处大概率匹配不上，
`stripSynthesizedMethods` 实际上剥不掉 setter，只剥得掉 getter**。

这是**从 RuntimeViewerCore 原样迁移过来的既有行为，不是本轮引入的**。本轮刻意没有「顺手修」：
提案的验收标准是输出与迁移前逐字符一致，改掉它会让所有开着这个开关的输出发生变化，
属于行为变更，应当单独提案并配回归测试。

## 与提案的差异汇总

| 提案怎么说 | 实际怎么做 | 原因 |
|---|---|---|
| 3 处 `@AssociatedObject` 换成非 ObjC-runtime 实现 | 原样保留 | 该库本身已支持 Linux，提案的归因有误 |
| （未提及 `FoundationToolbox`） | 去掉该依赖，3 处改写成标准库调用 | 当时认为它才是真正阻断 Linux 的那个。**0005 订正**：`ObjCDump` 从另一条边把它带了回来，改写没有保住 Linux（改写本身保留） |
| MachOSwiftSection 源码零改动 | 改了 1 个文件（补 1 行 import） | 抽包后传递可见性断掉 |
| `ObjCGenerationOptions` 放 `ObjCInterface` | 放 `ObjCDeclarationRendering` | 否则依赖倒挂 |
| 新仓库位于 `/Volumes/Repositories/Private/Org/MxIris-Reverse-Engineering/` | 位于 `/Volumes/Code/Personal/` | 提案写的路径在本机不存在，与其余仓库同放一处 |
| 新仓库定名 `MachOExtensions` | 定名 `MachOKitExtensions` | `MachOExtensions` 读起来像是给「MachO」模块写的扩展，而它扩展的是 `MachOKit` 这个库。提案正文保留原名作为决策快照，以决策日志末条为准 |
| 整个 `OutputTransformer` 并入 `swift-semantic-string` | 只并入命名空间与 `Module` 协议；具体模块分别落到 `SwiftOutputTransformer`（MachOSwiftSection）与 `ObjCOutputTransformer`（MachOObjCSection），聚合 `Configuration` 落到 RuntimeViewerCore | 通用字符串包不该携带任一方的领域词汇表。命名空间留在通用包是硬需求，否则两边同名 `Transformer` 在 RuntimeViewer 里歧义 |

## 验证边界

- **Linux 未实测**：本机无 Docker，无法真正跑 Linux 构建。已做的是静态核对 ——
  `MachOKitExtensions` 与三个新 target 的源码不含任何 Darwin-only API，
  依赖链（MachOKit / AssociatedObject / Semantic / OrderedCollections）均声明支持 Linux。
  **0005 订正**：这次核对只顺着直接声明的依赖边走，漏了 `ObjCDump → ObjCTypeDecodeKit →
  FoundationToolbox`，结论因此是错的 —— 本库在 Linux 上构建不过。
- **远程依赖未验证**：`MachOKitExtensions` 尚未推送到 GitHub，`swift-semantic-string` 的
  `0.3.0` 尚未打 tag。所有构建均在 `USING_LOCAL_DEPENDENCIES=1` 下完成；
  远程模式要等仓库推送并打 tag 后才能验证。
- **MachOSwiftSection 的 Xcode fixture 测试跑不了**：`XcodeMachOFileName.swift` 硬编码
  `/Applications/Xcode-26.4.0.app/`，本机没有该版本，`glob` 落空即 `fatalError`。
  这是先前就存在的环境依赖，与本轮无关。
