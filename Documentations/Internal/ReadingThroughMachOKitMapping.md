# 读字节只走 MachOKit 的映射

> 面向维护者的实现说明。没有对应提案：这是一次明显的 bug 修复，关闭 [2026-12-05 的代码体检](../Reviews/CodebaseAudits/CodebaseAudit20261205.md)里待确认的 #11。
>
> 记录 2026-12-09 修掉的一处崩溃：核心 target 为它读过的每个文件另开一份内存映射，每份占一个文件描述符，打开时用 `try!`。一个 macOS 27 的 dyld cache 有 80 多个文件，读一个框架连同它依赖的镜像，就能把进程默认的 256 个描述符用完，进程随即退出。

## 规则

核心 target（`Sources/MachOObjCSection/`）从 Mach-O 文件或 dyld cache 文件读字节，一律经 `MappedFileBytes`（`Util/MappedFileBytes.swift`）。它读的是 MachOKit 打开文件时已经做好的映射（`MachOFile.fileBytes`、`DyldCache.fileBytes`，SPI `Support`，MachOKit 0.55.102 起），同一次打开得到的所有实例共用这一份。**不另开映射，也不另开文件句柄**：另开一份就多占一个描述符，而打开可能失败。

- **偏移口径不变**：从文件开头算起，与原来另开的映射一样。fat 文件的切片从 `headerStartOffset` 起，cache 镜像的 header 在 `headerStartOffsetInCache`。落在别的 cache 文件里的地址，先经 MachOKitExtensions 的 `cacheAndFileOffset(for:)` / `cacheAndFileOffset(fromStart:)` 找到那个子 cache 和它文件内的偏移，再读那个 `DyldCache` 的字节（`MachOFile.fileBytesAndOffset(forAddress:)` / `(forOffset:)`）。
- **`MappedFileBytes` 持有它取自的 `MachOFile` 或 `DyldCache`**（两者都是 class）。查找时可能临时造出一个子 cache 或主 cache，调用方用完就丢；字节的生命周期跟着这个实例，不能只存指针。
- **读失败的规则沿用[读损坏的二进制不崩溃、不卡死](DamagedBinaryReading.md)**：列表读成空，单值读成 `nil`，C 字符串只在映射之内找结尾。原来会抛错的几处（`read(offset:as:)`、`readData(offset:upToCount:)`、`fileSlice`）改成返回可选值；条目数乘条目大小溢出时也读成空，原来会在乘法处 trap。
- **节不在镜像 header 所在文件里时**（iOS cache 的 `.linkeditdata`），原来经 `FullDyldCache` 的拼接映射找，现在经 `cacheAndFileOffset(for:)` 找到所在的子 cache，不再依赖 `FullDyldCache`。

以后在核心 target 里加读取代码，从 `fileBytesAndOffset(…)` 或 `MappedFileBytes(of:)` 取字节；看到 `.open(url:` 或 `MemoryMappedFile` 就是走错了。

## 症状

在 macOS 27.2 的宿主 cache（82 个文件）上，默认上限 `ulimit -n` 256：

```
swift-section interface --uses-system-dyld-shared-cache -p /System/Library/Frameworks/AVKit.framework/Versions/A/AVKit
MachOObjCSection/DyldCache+.swift:28: Fatal error: 'try!' expression unexpectedly raised an error: system error 24
```

退出码 133，没有任何输出。ContactsUI、ExtensionKit、GameSave、ImagePlayground、ImmersiveMediaSupport、SharedWithYou、StickerKit、SuggestedActions、PaperKit 同样崩；`ulimit -n 4096` 时都正常。

## 根因

`FileHandleHolder` 以 MachOKit 的 `fileHandleIdentity` 为键，为每个文件懒开一份 swift-fileio 的 `MemoryMappedFile`（`MachOFile+.swift`、`DyldCache+.swift` 各一处，`FullDyldCache+.swift` 还为整个 cache 开一份拼接映射），打开用 `try!`。MachOKit 自己已经为每个文件开了一份映射，这里再开一份，读一个 cache 镜像的 ObjC 元数据会碰到它 header 所在文件、主 cache、`.dylddata` 等好几个文件，每个都多占一个描述符；`swift-section` 还要读依赖闭包里的镜像，加起来超过 256，`open` 返回 `EMFILE`，`try!` 让进程退出。

这几处是上游代码，`FileHandleHolder` 引入于 `8378703`（p-x9，2026-02-09）。体检当时记为待确认，理由是触发要文件描述符耗尽；这次就是真的耗尽了。

## 改了什么

- 新增 `Util/MappedFileBytes.swift`，删掉 `Util/FileHandleHolder.swift`、`Extension/_FileIOProtocol+.swift`、`Extension/FullDyldCache+.swift`，以及 `MachOFile` 与 `DyldCache` 上的 `fileHandle`。
- `fileHandleAndOffset(…)` 改名 `fileBytesAndOffset(…)`，约 50 处调用点跟着改名，偏移照旧。
- `Package.swift`：MachOKit 下限抬到 0.55.102（`fileBytes` 从这一版起有）；核心 target 不再直接依赖 swift-fileio（它仍是 MachOKit 的依赖）。

## 测试

`Tests/ObjCMetadataSourceTests/SharedFileMappingTests.swift`，两条都在子进程里跑（`processExitsWith:`）：描述符数是整个进程的，并行的其他套件会改变它，压低的上限也会饿着它们。子进程先数打开的描述符（列 `/dev/fd`），把软上限压到「当前打开数 + 16」，读完再数一次，多出来就以「10 + 多开的个数」退出。

- 「Reading images of the host's dyld cache opens no descriptor」：经 `FullDyldCache.cachedHost` 取上面十个框架，逐个跑 `ObjCInterfaceIndexer.prepare()`。没有宿主 cache 时跳过。修复前子进程 SIGTRAP（`try!` 遇到 `EMFILE`）。
- 「Reading a standalone file opens no descriptor」：读测试自带的 `libObjCSection64BitFixture.dylib`。修复前退出码 11，即多开了一个描述符。

`DyldCacheSubCacheReadTests` 里「两次读同一子 cache 共用一份映射」改为比较字节的起始地址；「holder 里的文件随 owner 释放」一条随 `FileHandleHolder` 一起删掉。

## 验证

在 Ultra（macOS 27.2）上，用改后的 MachOObjCSection 编 MachOSwiftSection `next` 的 release `swift-section`，默认上限 256 下对上面十个框架跑 `interface --uses-system-dyld-shared-cache`，全部退出码 0。AVKit 在上限 256 与 4096 下的输出逐字节相同，也与修改前的 CLI 在 4096 下的输出逐字节相同；修改前的 CLI 在 256 下退出码 133。
