# 代码审查的已裁决清单

代码审查报出、但判定为**不修**或**误报**的问题记在这里，连同理由和推翻条件。每次审查先对照这份清单：
已裁决且理由仍成立的直接跳过，不再重走一遍判断；新证据推翻了理由的，更新这里并重新裁决。

确认为真并已修复的问题不记在这里，它们的记录是修复提交和随之落地的回归测试。

## 不修

| 日期 | 问题 | 位置 | 理由 | 推翻条件 |
|---|---|---|---|---|
| 2026-10-27 | `diff --summary-only` 用 `print` 输出结论，`-o` 被忽略，CI 读文件时找不到结论 | `Sources/objc-section/Commands/DiffCommand.swift` | objc-section 命令行在 swift-section 带着 `objc` 子命令发版后整体删除（见 [0010](../Evolutions/0010-remove-objc-section-cli.md)）；swift-section 的 `objc diff` 另有实现，没有这行 `print` | 0010 被否决或长期搁置 |
| 2026-10-27 | `--architecture` 的帮助文字说不指定就用当前架构，遇到 fat 二进制却直接报错要求指定 | `Sources/objc-section/Models/MachOOptionGroup.swift` | 同上，命令行即将删除。这个选项组按注释与 swift-section 的同名选项组逐字一致，那边的帮助文字值得另行核对 | 同上 |
| 2026-10-27 | `MachOImageCache` 只按镜像序号做 key，不区分是哪一份缓存 | `Sources/MachOObjCSection/Extension/DyldCacheLoaded+.swift` | 它服务于 `DyldCacheLoaded`，即本进程已载入的那一份共享缓存，一个进程里只有一份，序号不会撞 | 出现在同一进程里读取多份已载入缓存的用法 |
| 2026-10-27 | 索引器按名字存类和分类，同名的后者覆盖前者，diff 的键碰撞诊断因此对类和分类永远不会触发 | `Sources/ObjCIndexing/ObjCInterfaceIndexer.swift` | 正常链接出来的镜像里没有同名项：同名类在链接时就撞符号；Swift 按模块给扩展的分类起名，但实测本仓库测试包里两个文件对 NSString 的扩展链接后只剩一个分类。0006 把「同一 image 里的同名类」当作碰撞的现实来源，这个前提不成立，诊断通道留给手工构造的输入。2026-10-29 补记：[image 组](../Evolutions/0016-objc-evolution-image-groups.md)里，两个 image 都有的同名类会触发这条诊断，这是它在单 image 之外的现实来源；单 image 的结论不变。同日再补：这条裁决只管类和分类这一级。成员级的碰撞在单 image 里是常态，链接器把分类并进类后，一个类里同一个属性常有好几份，按 [0017](../Evolutions/0017-objc-duplicate-member-selection.md) 处理，见实现说明「同一容器里的重复成员」 | `ObjCIndexingTests` 的 `sameNamedCategoriesAreAllIndexed` 失败，或找到一个确实含同名项的镜像 |
| 2026-12-05 | 类按含 `swiftClassFlags` 的 `Layout` 读，比 `class_t` 多读 4 字节，类或 stub 贴着未映射的页时会越页 | `Sources/MachOObjCSection/Protocol/Class/ObjCClassProtocol.swift`、`MachOFile+ObjectiveC.swift` | 独立文件里数据段后面总有 `__LINKEDIT`，多读的 4 字节不会出文件；进程内要类或 stub 正好贴着未映射的页才出错，实际碰不到。字段留在 `Layout` 里是有意的，代价已记在 [`swiftClassFlags` 留在类布局里](SwiftClassFlagsInClassLayout.md) | 找到一个类或 stub 位于映射末尾的真实镜像 |
| 2026-12-05 | `ObjCCodeReferences` 里有两套「由类对象找 `class_ro_t`」：`ObjCInstanceVariableNames` 按手写偏移读裸内存，`ObjectiveCClassIndex` 经模型读 | `Sources/ObjCCodeReferences/ObjCInstanceVariableNames.swift`、`ObjectiveCClassIndex.swift` | 手写偏移那套是为扫描快 30% 有意保留的，文件注释写明了理由；合并会丢掉这部分性能 | runtime 改了 `class_rw_t` / `class_rw_ext_t` 的布局，或两者的性能差距消失 |
| 2026-12-05 | 上游留下的死代码：`FixupResolvable.swift` 三段 `#if false`、`ObjCMethod.swift` 两段注释掉的 `init(_ pointer:)`、`LoadCommandsProtocol+.swift` 里没人用的 `data` / `dataConst` 等属性、没有引用的 `isSimulatorIPhone`、`fileStartOffset`、`readAllData()` 与 `protocol ListArray`、只剩一行 `#include` 的 `dummy.c` | `Sources/MachOObjCSection/`、`Sources/MachOObjCSectionC/dummy.c` | 都是 p-x9 写的上游代码，删掉会在合并上游时冲突；没有运行时代价 | 上游自己清理了，或 fork 不再合并上游 |
