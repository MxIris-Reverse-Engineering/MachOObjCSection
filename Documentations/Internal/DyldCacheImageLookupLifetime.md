# dyld cache 镜像查找表只存值

> 面向维护者的实现说明。没有对应提案：这是一次明显的 bug 修复，来自 [2026-12-05 的代码体检](../Reviews/CodebaseAudits/CodebaseAudit20261205.md)（#1）。
>
> 记录 2026-12-05 修掉的一处泄漏：在一份 dyld cache 里按地址、或按 ObjC header 序号找过一次镜像，这份 cache 文件连同它的几千个 `MachOFile` 和内存映射就再也不释放。RuntimeViewer、跨版本 diff 这类在一个进程里反复打开 cache 的用法，内存只增不减。

## 规则

`Util/DyldCacheImageLookup.swift` 的查找表挂在 cache 文件句柄的 identity box 上（`OwnerAttachedValues`，关联对象，强持有），本意是跟着句柄一起释放。所以**表里只存值，不存 `MachOFile`，也不存与这个文件共用句柄的 `DyldCache`**：

- 按地址找镜像的表（`CacheImageAddressTable<CacheImage>`）只存镜像路径和镜像头在文件里的偏移。命中时用调用方传进来的 cache 现造 `MachOFile`，只读一次 Mach-O header。
- ObjC header 信息只存值（`ObjCHeaderOptimizationRO64` 等），不存 MachOKit 的 `LocatedValue`，因为后者带着找到它的 `DyldCache`。
- 按 header 序号找到的镜像只存「哪个文件、镜像路径、偏移」。命中时，镜像在调用方的文件或主 cache 里，就用那个 `DyldCache`；在别的子 cache 文件里，就用 `DyldCache(subcacheUrl:mainCacheHeader:)` 打开一次并缓存在表里。这样打开的子 cache 有自己的句柄，只记主 cache 的 header，不持有主 cache 实例，所以缓存它不会回指表所挂的句柄。不要改用 `DyldSubCacheEntry.subcache(for:)`：它打开的子 cache 强持有传入的主 cache，存进表里就又成环了。

以后往这张表里加任何东西，先问一句：它能不能顺着引用走回这个文件的句柄？能，就只存算出它所需的值。

## 环是怎么形成的

文件句柄（MachOKit 的 `MemoryMappedFile`）→ 关联对象 → identity box → 关联对象 → 查找表 → 表里的 `MachOFile` → 它的 `fileHandle` 与 `_cache`（同一个句柄）。从 cache 造出的 `MachOFile` 共用 cache 的句柄（MachOKit `MachOFile.init(url:imagePath:headerStartOffsetInCache:cache:)`），这正是 identity box 能让同一文件的各个实例共用一张表的原因，也是成环的原因。非 ObjC 平台的回退 `WeakKeyStrongValueMap` 同样成环：值强持有键。

MachOKit 对 `fileHandleIdentity` 的文档写的就是「用作外部弱缓存的 owner key，跟随句柄的生命周期」，挂在上面的值本来就不能回指句柄。

## 来历

`99edbb1`（2026-11-06，MachOSwiftSection 的 machofile-performance 提案的一部分）为了不在每次读协议、类、分类指针时遍历 cache 里约四千个镜像，加了这张按文件建一次的表和按 header 序号的缓存，把 `MachOFile`（后者是 `LocatedValue<MachOFile>`）直接存了进去。之前的实现每次都重新遍历，不缓存，也就没有环。紧接着的 `2d44bf0` 又缓存了 ObjC header 信息，存的是带 `DyldCache` 的 `LocatedValue`。两个提交都随 0.8.206 发布。

## 代价

返回的 `MachOFile` 不再是同一个实例，挂在实例上的 MachOKitExtensions 缓存（`machO.cached`）对它是冷的。实测没有看出影响：在本机（Ultra）上，`ObjCEvolutionInterfaceArchivedCacheTests` 的「Each class UIFoundation loses in 13.0 …」一条读多个版本的归档 cache，修改前后交替串行各跑两次：

| | 第一次 | 第二次 |
|---|---|---|
| 修改前（`34d2380`） | 18.42 秒 | 18.27 秒 |
| 修改后 | 17.87 秒 | 17.78 秒 |

两轮跑的时候机器上都另有构建在跑（1 分钟负载 18–25），差别在噪声范围内。

## 测试

`Tests/MachOObjCSectionTests/DyldCacheImageLookupLifetimeTests.swift`，用本机的 dyld cache，没有时跳过：

- 在 `autoreleasepool` 里打开 cache、做一次查找，出来后用弱引用看 cache 有没有被释放。按地址查的那条看 Foundation 所在的子 cache 文件和主 cache，按 header 序号查的那条看主 cache。修复前这两条都失败。
- 另有一条不做查找的对照，证明「没人持有就会释放」这个前提成立。
- 两条「查两次答案一样」，钉住现造的 `MachOFile` 与原来的答案一致。注意 `machO(containing:)` 只回答发问那个文件里的镜像：在 macOS 27 的 cache 上，Foundation 的镜像头不在主 cache 文件里，要用它所在的子 cache 去查。

进程内（`DyldCacheLoaded`）的两张表 `LoadedCacheImageAddressTables` 按设计活到进程结束：本进程载入的共享 cache 不会卸载，不在这次范围内。
