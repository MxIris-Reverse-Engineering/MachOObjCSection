# 读损坏的二进制不崩溃、不卡死

> 面向维护者的实现说明。没有对应提案：这是一组明显的 bug 修复，来自 [2026-12-05 的代码体检](../Reviews/CodebaseAudits/CodebaseAudit20261205.md)（#2–#6）。
>
> 记录 2026-12-05 修掉的几处问题。被读的二进制里有一个字段坏了——列表的条目数被改大、节或段声称的长度超过文件、名字指针指到文件之外、超类指回自己——读取器就会让整个进程退出或永远不返回。MachOSwiftSection 在一个进程里读一台机器上的全部二进制，一个坏文件就会断送整批。

## 规则

从被读的文件里得到的偏移、长度、条目数都不可信。读到文件之外的东西时，答案是「少」，不是崩溃：

- **文件读取不写 `try!`、不加 `precondition`。** `Util/MappedFileBytes.swift` 里的读取辅助函数（原来在 `Extension/_FileIOProtocol+.swift`，见[读字节只走 MachOKit 的映射](ReadingThroughMachOKitMapping.md)）按两种方式失败：
  - 读列表（`readDataSequence`）失败时返回空序列，列表读成没有条目；
  - 读单个值（`read(offset:)`、`read(offset:swapHandler:)`、`readDataInFile(offset:length:)`）失败时返回 `nil`。只保留返回可选值的版本，调用点一律 `guard let … else { return nil }`。
- **读 C 字符串只在映射之内找结尾。** `MappedFileBytes.readString(offset:)` 先判偏移在文件内，再用 `memchr` 在到文件末尾为止的范围里找 NUL；找不到就是 `nil`，不读映射之外的内存。
- **遍历 `__objc_methlist` 时，一张表的条目大小和它的种类对不上，就结束遍历**，不再 `preconditionFailure()`：下一张表从哪里开始已经无从判断。文件版和进程内版同样处理。
- **沿超类链走，记下走过的类名**（原来在 `ObjCInterfaceIndexer.infoWithSuperclasses`；2026-12-09 索引改为按需解析后，在 `infoChain(of:in:keepsOwnInfoInSession:)` 与只读名字的 `chainNames(of:ownName:)`）。遇到走过的名字就停；读不出名字的类也停，因为它既渲染不出来，也无从判断是不是已经走过。宿主补充的类那条路（同一文件的 `visitedClassNames`）原本就这样防环。
- **渲染对象类型时，名字里的 `>` 出现在第一个 `<` 之前，就当成普通类名**原样打印（`ObjCDump+SemanticString.swift` 的 `.object`），不再拼出下界大于上界的区间。

打开文件本身的 `try!`（`MachOFile+.swift`、`DyldCache+.swift`、`FullDyldCache+.swift` 里的 `.open`）当时不在范围内，体检记为待确认（#11）；2026-12-09 文件描述符耗尽时真的崩了，连同这几处另开的映射一起删掉，见[读字节只走 MachOKit 的映射](ReadingThroughMachOKitMapping.md)。

## 修复前的症状

| 损坏 | 修复前 | 修复后 |
|------|--------|--------|
| 类的方法列表条目数改成 `0x00FFFFFF` | `readDataSequence` 越界，`try!` 以 SIGTRAP 退出 | 方法列表读成空 |
| `__objc_methlist` 节的长度改成 256 MB | `objc.methods` 整节读取越界，SIGTRAP | `objc.methods` 为 `nil` |
| 一张相对方法列表去掉「相对」标志 | `preconditionFailure()`，SIGTRAP | 遍历在这张表前结束 |
| 类名指针指到文件末尾之后 32 MB（`__LINKEDIT` 声称多出 64 MB） | 读映射之外的内存：这次实测读回了一个非空的串，换个内存布局就是段错误 | 类名为 `nil`，另一个类照常 |
| 类的超类指回自己 | `prepare()` 永不返回，结果数组无界增长 | 超类链只有它自己 |
| 类型编码 `@"A>B<C"` | 渲染时区间下界大于上界，SIGTRAP | 打印成 `A>B<C *` |

前四种和第六种是上游 p-x9 的代码（2024-05 至 2025-07），第五种是本 fork 的索引器（2026-08-10）。这次改动了核心 target 的上游代码，已在 [例外清单](ObjCMetadataSourceGenericization.md#为什么-shim-协议不放进核心-target) 登记。

## 来历

- 读取辅助函数是 2025-05 从 MachOKit 原样抄来的（文件头注明了出处），当时就是 `try!` 加 `precondition`。
- 上游 `a11b232`（2025-10-12）把 `_readClasses` 改成了先 `try?` 取节的切片，分类和协议跟着改了，`objc.methods` 那处整节读取没有跟上。
- 超类链的防环在 0014（2026-10-27）只加给了宿主补充的类。

## 测试怎么钉住这些

`Tests/ObjCMetadataSourceTests/MalformedInputTests.swift` 用 `MalformedFixture` 现编一个小 dylib：两个隐藏的类、一个属性、两个方法。它用 `LC_DYLD_INFO_ONLY` 链接（`-Wl,-no_fixup_chains`），指针槽里直接是目标地址，测试改写一个槽就能让指针指到别处。每个测试在完好文件的副本上改几个字节：

- **会崩溃或卡死的情形放进子进程**（`#expect(processExitsWith: .success)`），回归时只让这一个测试失败，不会带走整个测试进程。卡死的那条在子进程里设了 5 秒的看门狗，以 124 退出。
- **前提另有测试**：完好的夹具读得出全部方法和超类（`intactFixtureReadsWhole`），名字确实指到了文件之外（`damagedNamePointsPastTheFile`）。前提不成立时，「修复后通过」就证明不了什么。

渲染的那条在 `Tests/ObjCDeclarationRenderingTests/ObjectTypeNameRenderingTests.swift`。

## 边界

- 读取失败和「本来就没有」现在看起来一样：坏掉的列表读成空，调用方分不出来。这是有意的取舍，这些 API 原本就用 `nil` 和空表示「没有」，加一个错误通道要改全部公开签名。
- 进程内（`MachOImage`）的读取直接解引用指针，不经这些辅助函数，这次只改了方法表遍历那一处。进程内的指针来自 runtime 已经加载的镜像，损坏的可能性小得多；跨平台 `dlopen` 的情形由 `Support/MemoryProbe.swift` 先探测。
