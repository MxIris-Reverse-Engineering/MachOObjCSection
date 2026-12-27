# 零填充内存，以及排在它之后的目标

> 面向维护者的实现说明。没有对应提案：这是一次明显的 bug 修复。
>
> 记录 2026-12-26 修掉的一个问题：单独的文件里，一个段排在零填充内存之后时，「离镜像起点多远」不等于「在文件的哪个位置」。
> 相对方法列表与指针槽位都把前者当成了后者：方法名读成空，可执行文件里一个类都读不出来。

## 规则

零填充内存（例如 `__DATA,__bss`）占地址，不占文件字节。它后面还有段时，从那里往后，内存里的距离比文件里的距离大。所以：

- **相对字段按内存走。** 相对方法列表的 `name`、`types`、`imp` 存的是内存里的距离，经 `MachOContext(machO).advanceAddress(_:by:)`（MachOKitExtensions 的 `MachOReading`）换算到文件偏移，不能直接加在文件偏移上。
- **rebase 给的是离镜像起点的距离。** 先加上镜像的首选加载地址得到地址，再用 `fileOffset(of:)` 按段换算。`MachOFile.resolveRebase(_:)` 已经这样做，它返回的 `address` 是真正的地址，`offset` 是文件偏移。指向本镜像导出符号的 bind 也按这一条换算。

链接器平时只在 `__DATA` 后面放 `__LINKEDIT`，碰不到这种布局。Xcode 自带的 GameServices 就有：`__DATA_DIRTY` 排在 `__DATA` 后面。

- **目标自己就在零填充内存里时，读出来是 0。** 文件里没有它的字节，而 `fileOffset(of:)` 照样会答出一个位置，落在后一个段里。读之前先问 `MachOFile.isZeroFilled(atAddress:)`。真实的例子是 Swift 类的字段偏移变量：前面有大小不定的字段（类型来自 resilient 模块，例如 `UUID`）时，编译器写不出偏移，变量留 0，等运行时填；`offset(in:)` 读成 0，不返回 `nil`，因为 `info(in:)` 会丢掉读不到偏移的 ivar。渲染时除 `isa` 外偏移为 0 的一律写 `offset: unknown`：`isa` 之外没有哪个 ivar 真的在 0，macOS 27.2 的 AppKit、Foundation、SwiftUI、SwiftUICore 里这样的 677 个全在有父类的类里。Xcode 27.2 的 IDEFoundation 有 226 个这样的变量，修之前印出来的是 `__LINKEDIT` 里的字节。

dyld cache 里的镜像不受影响：那里所有偏移都从共享区起点算，段之间没有这种差别。进程内读取也不受影响。

## 为什么以前看不出来

- **相对列表**：列表、选择器引用与代码通常都在零填充内存之前，两种距离相等。
- **指针槽位**：`fileOffset(of:)` 收的是地址，以前交给它的却是距离。
  - 库从地址 0 起，距离就是地址，结果碰巧对，包括目标排在后面的时候。所以只拿库测试发现不了。
  - 可执行文件开头是 4 GB 的 `__PAGEZERO`，每一个这样的距离都落在它里面，被原样还回来。目标在零填充内存之前时，距离又恰好等于文件偏移，于是平时也对；目标一排到后面，就读到别的字节上。

## 测试怎么钉住这些

`Tests/ObjCMetadataSourceTests/LateSegmentMethodListTests.swift`：同一份源码编成库与可执行文件，用 `-rename_section` 把方法列表、三种名字字符串、或两者一起挪到零填充内存之后，共 8 种组合，读出的类名、方法名、类型编码与实现地址都要与没挪的一样。

`Tests/ObjCMetadataSourceTests/ZeroFilledIvarOffsetTests.swift`：一个 Swift 类，`UUID` 字段与它后面那个字段的偏移变量都在零填充内存里，读出 0；前面那个字段照常读出 8。
