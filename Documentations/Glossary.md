# 术语表

MachOObjCSection 专有名词与约定用法。

跨项目通用的术语收录在全局术语表（iCloud Global 镜像的 `Documentations/Glossary.md`），
本表只收本项目特有的，不重复登记。与 diffing 相关的三条通用术语在全局表：
**baseline snapshot（基线快照）**、**identity key 与 payload key（身份键与载荷键）**、
**lineage（生命线）**。

提案或专题文章引入新术语时，**同批次**登记进本表。

## 术语

按英文名 / 标识符字母序排列。

### comment structure marking（注释结构标记）

`marksCommentStructure`（`ObjCInterfaceBuilder` 的构造参数、`ObjCRenderingContext` 的属性）打开后，渲染出的每条注释
都包进 swift-semantic-string 的 `AnnotationRegion`，标出它是哪一种（`impAddress`、`ivarOffset`……），每一段（`// `、
label、separator、value……）包进 `AnnotationSegment`，标出它的角色；冻结后用 `separatingAnnotationRegions()` 读回一张表，
文字与不打标记时完全相同。宿主据此把注释画成标签，而不必解析注释文本。与 [marked rendering](#marked-rendering标记渲染)
是两回事：标记渲染标的是「哪段内容受哪个开关控制」，本条标的是「注释的每一段是什么」，两者可以叠用。
MachOSwiftSection 的同名开关在 `SwiftDeclarationPrintConfiguration` 上。

- **主要出现在**：`Sources/ObjCDeclarationRendering/ObjCComment.swift`、
  `Sources/ObjCDeclarationRendering/AnnotationRegion+ObjCCommentKinds.swift`
- **延伸阅读**：[提案「给 ObjC 注释标出种类和各段的角色」](Evolutions/0020-objc-comment-structure-marking.md)、
  [使用指南](Guides/ObjCSectionCommandLine.md#库调用方标出注释的结构)

### evolution interface（演进合并头文件）

同一个二进制 N ≥ 2 个版本的头文件按声明合并成的一份：外观与 `objc dump` 相同，有变化的声明带存在位图和
「在哪一版加入、删除、修改」的注释，删掉的声明留在它最后出现的位置。每条注释都是 `ObjCAPIEvolution` 里的一条
lineage，没有注释就是整条轴上都在、从没变过；唯一的例外是 struct 或 union 类型的 ivar 里逐个字段的注释，它们由各版本的
渲染比出，不是 lineage。与 lineage 报告（`objc evolution` 的输出）是同一份事实的两种视图：
报告逐条列变化，这一份把变化摆回声明原处。MachOSwiftSection 的 `evolution --interface` 是 Swift 一侧的同名视图。

- **主要出现在**：`Sources/ObjCInterface/ObjCEvolutionInterfaceBuilder.swift`、`Sources/ObjCInterface/Internal/`
- **延伸阅读**：[提案 0015](Evolutions/0015-objc-evolution-interface.md)、
  [使用指南](Guides/ObjCSectionCommandLine.md#库调用方把-n-个版本合并成一份带演进标注的头文件)

### fork numbering（fork 版本号）

本仓库是 `p-x9/MachOObjCSection` 的 fork，自己的发布版本号写作 `<上游 major>.<上游 minor>.<P>NN`：前两段跟随所基于的上游版本；第三段是百位不为 0 的三位数，百位 `P` 跟着合入的上游补丁号走，后两位逐次递增。合入上游 0.8.0、0.8.1 期间发的是 `0.8.100`–`0.8.111`，合入上游 0.8.2 后从 `0.8.200` 起编。三位数的第三段与上游自己的一两位补丁号（`0.8.2` 之类）永不相撞。这个号就是 tag 名，也是 SwiftPM 的包版本（下游 `from:` / `exact:` 依赖的就是它）。`objc-section --version` 停在 0.8.204：命令行此后不再发布，`Version.swift` 不再跟着改。

- **主要出现在**：本仓库的 tag、[文档索引的「发版」一节](README.md#发版)、`Sources/objc-section/Version.swift`（停在 0.8.204）
- **延伸阅读**：[提案 0009](Evolutions/0009-objc-section-release-automation.md)（建立发布流水线）、[提案 0010](Evolutions/0010-remove-objc-section-cli.md)（退役）

### image group（image 组）

演进里一个版本交给比较的一组 image，主 image 在前（AppKit，再加 UIFoundation、CollectionViewCore 等它的声明搬去的库）。
一个版本的几个 image 先合并成一份快照再比较：class 取组里第一个有它的 image，同名 category 合成一个容器，各 image
自带的 protocol 副本去重。组里的 image 可以在轴上中途加入；一个版本的组为空，就是这个版本什么都没有。

- **主要出现在**：`Sources/ObjCDiffing/ObjCAPIImageGroup.swift`、`ObjCAPIEvolutionBuilder.swift`
- **延伸阅读**：[提案 0016](Evolutions/0016-objc-evolution-image-groups.md)、
  [实现说明的 image 组一节](Internal/ObjCAPIDiffDesignAndLimitations.md#image-组几个-image-当作一个-api-面)

### image move（搬家）

image 组演进里的一种记录：声明在一次跳变两侧都在，所在的 image 集合却变了（`ObjCImageMove`）。报告写成
`> moved in 14.0: AppKit → UIFoundation`。成员只在换法与所属容器不同时才单独记；protocol 不记；搬家不影响兼容性判定。

- **主要出现在**：`Sources/ObjCDiffing/ObjCAPIEvolution.swift`、`ObjCAPIEvolutionBuilder.swift`
- **延伸阅读**：[提案 0016](Evolutions/0016-objc-evolution-image-groups.md)

### index record（索引记录）

`ObjCInterfaceIndexer` 在 `prepare()` 之后为每个类、协议、category 与补充类留下的轻量值：`ObjCClassRecord`、
`ObjCProtocolRecord`、`ObjCCategoryRecord`、`ObjCSuppliedClassRecord`。只有名字、读它用的元数据、父类名与协议名
这类列出与建关系所需的东西，没有任何成员；成员在打印时经 `classInfoChain(forName:in:)` 等入口按需解析。不要与
`ObjCDiffing` 的 `ObjCMemberRecord`（diff 用的成员记录）混淆。

- **主要出现在**：`Sources/ObjCIndexing/ObjC*Record.swift`、`ObjCInterfaceIndexer.swift`
- **延伸阅读**：[实现说明「索引只留记录，成员打印时才解析」](Internal/ObjCRenderingAndIndexingImplementation.md#索引只留记录成员打印时才解析)、
  [使用指南](Guides/ObjCSectionCommandLine.md#库调用方索引只留记录成员打印时才解析)

### key namespace（键命名空间）

`ObjCAPIKey` 的前缀约定：`class:` / `protocol:` / `category:`（容器）、
`method:-` / `method:+`（实例 / 类方法 + selector）、`property:-` / `property:+`、
`ivar:`、`adopts:`（直接协议采纳）、`superclass`（伪成员）。前缀保证不同种类的成员
永不碰撞，同时它就是 baseline 的事实持久化格式——**任何变更必须 bump
`ObjCAPISnapshotDocument.currentFormatVersion`**。完整格局表见
[实现说明](Internal/ObjCAPIDiffDesignAndLimitations.md)。

- **主要出现在**：`Sources/ObjCDiffing/ObjCAPIKey.swift`、`ObjCMemberRecord.swift`
- **延伸阅读**：[提案 0006](Evolutions/0006-objc-api-diff-and-evolution.md)

### marked rendering（标记渲染）

`ObjCInterfaceBuilder` 的 `markedClassInterface` / `markedProtocolInterface` / `markedCategoryInterface` 产出的渲染：
不按生成开关过滤（strip、注释与 `printExportedDeclarationsOnly`），所有成员与注释都渲染出来，每段受开关控制的内容包进
swift-semantic-string 的 `VisibilityRegion`（整个被导出过滤排除的类或类别则用 `markAtoms` 原地标），条件记在原子的
`identifier` 上，所以文字与「全部显示」逐字节相同。冻结后用
`separatingVisibilityRegions()` 拆出区域表，再按某组开关的 `isVisibilityOptionEnabled(_:)` 投影，得到的结果与
普通入口（不带 `marked` 的那三个）按这组开关渲染完全相同。「可见性区域」「投影」是 swift-semantic-string 的术语，
定义见其 `docs/VisibilityRegions.md`。

- **主要出现在**：`Sources/ObjCInterface/ObjCInterfaceBuilder.swift`、
  `Sources/ObjCDeclarationRendering/ObjCOptionalContentMarking.swift`
- **延伸阅读**：[提案 0011](Evolutions/0011-visibility-regions.md)

### ObjCAPIModule 与 ObjCAPISnapshot 之别

同一份声明数据的两种形态，不可混用：**module** 是 live 输入（持有 ObjCDump 的
`*Info` 值，含递归协议树，不可序列化），**snapshot** 是冻结产物（只剩键与签名的纯值，
`Codable`，即 baseline 的内容）。`ObjCAPIDiffer.snapshot(of:)` 是两者之间唯一的桥，
也是全模块唯一接触模型知识的地方。

- **主要出现在**：`Sources/ObjCDiffing/ObjCAPIModule.swift`、`ObjCAPISnapshot.swift`

### ObjCExportStatus（导出状态）

一个 ObjC 类或实例变量的**链接可见性**——镜像的 export trie 里有没有符号落在它的位置上：类看
类对象，实例变量看偏移指针所指的变量。clang 在那里放 `_OBJC_CLASS_$_<类名>` /
`_OBJC_IVAR_$_<类名>.<ivar 名>`，Swift 放类型元数据 `$s…CN` / 字段偏移 `$s…Wvd`。三态：`exported` /
`notExported` / `imageHasNoExportInformation`，最后一态是**镜像级**的「无从判断」
（`.o` 目标文件、读不到 linkedit 的镜像），绝不可当作「未导出」使用。

三条必须记住的边界：

1. **这是符号表事实，不是访问级别。** ObjC 没有 `public` / `private` 可供恢复，
   能说的只有「dyld 能不能从别的镜像解析到这个符号」。
2. **协议与分类判不了，不是漏做。** ObjC 协议符号一律 `private extern`，从不进
   export trie；分类没有自己的符号。所以 API 里没有这两个入口。
3. **查询是 per-image 的。** 只能拿本镜像列出的记录去问。按名字查的旧接口（已 deprecated）
   对 Foundation 查 `NSArray` 得到 `notExported`——该类由 CoreFoundation 定义并导出。

生成开关 `printExportedDeclarationsOnly` 按它去掉确定未导出的类、ivar 与类别；宿主不经打印时问
`ObjCInterfaceIndexer.exportStatus(ofClassNamed:)`，`nil` 表示没有结论（别的镜像的类、宿主补充的类）。

- **主要出现在**：`Sources/ObjCMetadataSource/ObjCExportStatus.swift`、
  `Sources/ObjCMetadataSource/ObjCExportIndex.swift`、`Sources/ObjCIndexing/ObjCInterfaceIndexer.swift`、
  `Sources/ObjCInterface/ObjCInterfaceBuilder.swift`
- **延伸阅读**：[实现说明](Internal/ObjCExportStatusResolution.md)、
  [提案 0008](Evolutions/0008-objc-export-status.md)、
  [提案 0018](Evolutions/0018-objc-exported-declarations-only.md)

### ObjCRelationshipTable（关系表）

一个镜像的 ObjC 元数据说明的类型关系：谁继承谁、谁采纳哪个协议、哪个协议细化哪个协议，正反两个方向都能按 runtime 名查。创建 `ObjCInterfaceIndexer` 时传 `recordsRelationships: true` 才建，只存名字，不引用索引器与镜像。跨镜像、跨 ObjC 与 Swift 的查询由 MachOSwiftSection 的 `TypeRelationships` 把各镜像的表合成一张图来回答。

- **主要出现在**：`Sources/ObjCIndexing/ObjCRelationshipTable.swift`、`ObjCInterfaceIndexer.swift`
- **延伸阅读**：[实现说明「关系表：点名要才建」](Internal/ObjCRenderingAndIndexingImplementation.md#关系表点名要才建)、[使用指南](Guides/ObjCSectionCommandLine.md#库调用方查子类与采纳者)

### objcMember 区域（成员标记）

`ObjCInterfaceBuilder(marksMembers: true)` 打印头文件时，包住一个成员（方法、属性或实例变量）全部文本的 `AnnotationRegion`，连同声明后面同一行的地址注释。种类是 `objcMember(<键>)`，键与 `ObjCInterfaceMember.identifier` 相同，宿主据此从一行文本找到成员、或从成员找到它的位置。

- **主要出现在**：`Sources/ObjCDeclarationRendering/AnnotationRegion+ObjCMembers.swift`、`ObjCMemberIdentifier.swift`、`Sources/ObjCIndexing/ObjCInterfaceMember.swift`
- **延伸阅读**：[实现说明「成员列表与成员标记用同一套键」](Internal/ObjCRenderingAndIndexingImplementation.md#成员列表与成员标记用同一套键)、[使用指南](Guides/ObjCSectionCommandLine.md#库调用方成员列表与成员在头文件里的位置)

### protocol copy（协议副本）

类或 category 的属性表里，照抄所采纳协议某个属性声明的那条记录：identity 与 payload 都和协议的声明相同（协议成员
payload 末尾的 `|optional:` 段不计）。clang 编译采纳了协议的 category 时把协议的属性抄进它的属性表，链接器又把
category 并进类，所以一个类里同一个属性常有好几份，`hash`、`superclass`、`description`、`debugDescription` 最常见。
diff 与演进取同一 identity 的记录时先跳过协议副本，取类或 category 自己写的那份；协议副本也从不进 key collision 警告。
一个属性只剩协议副本时，它的事件带上声明它的协议（`viaProtocolName`，报告里写 `via <NSAKLayoutItem>`），合并头文件也不给
这样增删的成员写可用性宏。
不要与 image 组里「各 image 自带的 protocol 副本」混淆：那是 `__objc_protolist` 里整个 `protocol_t` 的拷贝。

- **主要出现在**：`Sources/ObjCDiffing/ObjCMemberSelection.swift`（`ObjCProtocolPropertyDeclarations`、
  `ObjCMemberSelection`）
- **延伸阅读**：[实现说明「同一容器里的重复成员」](Internal/ObjCAPIDiffDesignAndLimitations.md#同一容器里的重复成员)、
  [提案 0017](Evolutions/0017-objc-duplicate-member-selection.md)

### pseudo-member（伪成员）

不是真实成员、但被投影成成员记录参与 diff 的容器属性：目前只有 `superclass` 一个。
这样换父类报「类被 modified（old → new 并列）」而不是「整类 removed + added」，
保住「其余成员并未变化」的信息。

- **主要出现在**：`ObjCMemberRecord.makeSuperclass(superclassName:)`

### resolution session（解析会话）

`ObjCResolutionSession`：调用方为一批打印建的一次性缓存，传给每次按需解析，记下解析过的父类的完整信息，以及经
`protocolInfo(forName:in:)` 单独取过的协议，会话释放即全部释放。索引器自己不留这种缓存；会话不缓存被打印的类自身，
也不缓存一个类采纳的协议——它们随类的 `.recursive` 解析就地展开。

- **主要出现在**：`Sources/ObjCIndexing/ObjCResolutionSession.swift`、`ObjCInterfaceBuilder.swift` 各打印方法的
  `session:` 参数、`ObjCAPISnapshotBuilder.module()`
- **延伸阅读**：[实现说明「索引只留记录，成员打印时才解析」](Internal/ObjCRenderingAndIndexingImplementation.md#索引只留记录成员打印时才解析)

### supplied class（补充类）

镜像里没有 class object、由宿主补充给 `ObjCInterfaceIndexer` 的类（`ObjCSuppliedClass`）。
带 ObjC 祖先的 Swift 类里有三种不进 `__objc_classlist`：泛型类（镜像里只有 generic metadata
pattern 中的 `class_ro_t` 模板，`name` 为 NULL、ivar 偏移槽为空）、超类在开了 library evolution
的别的模块里的类、超类是泛型的类（后两种经 `__objc_stublist` 的 class stub 注册）。找它们的
`class_ro_t` 要读 Swift metadata，归宿主（MachOSwiftSection），本库只按宿主给的偏移、名字与超类名
读。补充类进 `classNames`、事件、渲染与 API snapshot，但只能经 `suppliedClassRecord(forName:)` 与
`suppliedClassInfoChain(forName:in:)` 查，`classRecord(forName:)` 与 `classInfoChain(forName:in:)` 对它返回 `nil`。不要与 class stub 本身混淆：stub 是 `__objc_stublist`
里那个不带元数据的占位记录，补充类是索引里的一个类。

- **主要出现在**：`Sources/ObjCIndexing/ObjCSuppliedClass.swift`、`ObjCInterfaceIndexer.swift`、
  `Sources/MachOObjCSection/Support/ObjCDump.swift` 末尾
- **延伸阅读**：[提案 0014](Evolutions/0014-host-supplied-classes.md)、
  [使用指南](Guides/ObjCSectionCommandLine.md#库调用方没有-class-object-的类由宿主补充)

### Swift import notes（Swift 导入标注）

头文件里只影响 Swift 怎么导入类、协议与成员的那些宏所说的事：`NS_SWIFT_NAME(...)`（Swift 里用的名字）与
`NS_REFINED_FOR_SWIFT`（Swift 里名字前加 `__`，原名留给包装它的 Swift 声明）。二进制不留它们的痕迹，本库
自己读不出；宿主有两个来源——读得到 Swift 一侧的（MachOSwiftSection）推出成员的 `NS_REFINED_FOR_SWIFT`，
`ObjCTypeIndexing` 从 SDK 的 API notes 读出两种——交给 `ObjCInterfaceBuilder`（`ObjCSwiftImportNotes`，两份用
`merging(_:)` 合并），渲染时成员的打在声明末尾、分号前，类与协议本身的（`declarationNote`）单独一行打在
`@interface` / `@protocol` 上面。形状照 Clang API notes 文件里的一个类：方法按 selector 与实例/类方法，属性按
名字与实例/类属性；每个标注是一个按宏加属性的值（`swiftName` 对应 `SwiftName`，`isRefinedForSwift` 对应
`SwiftPrivate`）。不是可选内容，不受 `ObjCGenerationOptions` 的开关管。

- **主要出现在**：`Sources/ObjCDeclarationRendering/ObjCSwiftImportNotes.swift`、`ObjCInterfaceBuilder.swift`、`Sources/ObjCTypeIndexing/`
- **延伸阅读**：[使用指南](Guides/ObjCSectionCommandLine.md#库调用方宿主给的-swift-导入标注)；跨仓库提案
  MachOSwiftSection 的 [0096 swift-first-imported-declarations](https://github.com/MxIris-Reverse-Engineering/MachOSwiftSection/blob/next/Documentations/Evolutions/0096-swift-first-imported-declarations.md)、
  [0105 swift-type-indexing-package](https://github.com/MxIris-Reverse-Engineering/MachOSwiftSection/blob/next/Documentations/Evolutions/0105-swift-type-indexing-package.md)（`NS_SWIFT_NAME` 与 SDK 的 API notes 这一来源）

### uniqueName

category 的索引与显示身份：`ClassName(CategoryName)`（如 `NSString(MyAdditions)`）。
category 自己的 `name` 不含目标类，同名 category 可以挂在不同类上，所以一切按名索引
的地方（索引器、diff 的容器键）用的都是 uniqueName。定义在 `ObjCMetadataSource`
（0006 起，从渲染层下沉），一行拼接，两处漂移的风险靠单一定义消除。

- **主要出现在**：`Sources/ObjCMetadataSource/ObjCDump+ModelDerivations.swift`
