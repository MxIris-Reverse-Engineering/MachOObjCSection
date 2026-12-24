# 进程内只读 `class_rw_t` 的前 16 字节

> 面向维护者的实现说明。没有对应提案：这是一处明显的 bug 修复，2026-12-24 修，0.10.106 发布。

`class_rw_t` 是 Objective-C 运行时给每个用过（realized）的类现建的可写数据，从类对象的 `data` 字段指过去。`ObjCClass64.classRWData(in: MachOImage)` 读它，再经它找到 `class_ro_t`（类名、方法表都在那里）。

## 问题

`ObjCClassRWData64.Layout` 照 objc4 的声明写成 32 字节：`flags`、`witness`、`index`、`ro_or_rw_ext`，再加 `firstSubclass` 与 `nextSiblingClass`。macOS 27.2.1 的运行时给一个类只分配前 16 字节，到 `ro_or_rw_ext` 为止；元类才分配全部 32 字节。读取器原来先探 32 字节可不可读，再整个载入，于是每读一个类就越过分配的末尾 16 字节：

| 场合 | 修复前 |
|------|--------|
| 平常 | 读到的是别的内存。要用的字段都在前 16 字节，结果对；`firstSubclass`、`nextSiblingClass` 是邻居的内容 |
| 那 16 字节恰在一段可读内存的最末尾 | 探不到，返回 `nil`：类的名字、方法都没有，不报错 |
| `libgmalloc`（每块内存后面接一页不可读的） | 每个用过的类都是上一行那样 |
| AddressSanitizer | 读到第一个用过的类就以 heap-buffer-overflow 中止进程 |

载入 AppKit、SwiftUI、WebKit 并把全部类都用过一遍：25,673 个类都是 16 字节，25,673 个元类都是 32 字节。平常碰上第二行的机会极小，这一次一个也没有。没有查过从哪个 macOS 版本起这样分配，也没有查过 iOS。

进程内同样整块载入的另外两种不受影响：同一版系统上量过，运行时分配的 `class_rw_ext_t`（255 个）都是 48 字节，运行时另建的 `class_ro_t`（30 个）都是 80 字节，都不小于读取器读的长度。

## 改法

- **只探、只读前 16 字节**（32 位是 12 字节），见 `ObjCClassRWData64.Layout.allocatedSize` 与 `init(readingAllocatedPartAt:)`。找 `class_ro_t` 只要这些。
- **`firstSubclass` 与 `nextSiblingClass` 留着，一律是 0**。删掉或改成可选值会破坏源码兼容，补丁版不能这样做；库自己从来不用它们。元类其实有这两个字段，也不读：读取器不该靠「是不是元类」去猜分配了多少。下一次有破坏性改动的版本可以删掉它们。

## 测试怎么钉住

`Tests/ObjCMetadataSourceTests/RealizedClassDataTests.swift`。平常跑不出这个错，所以自己造一个场面：映射两页，后一页设成不可读，把 16 字节的 `class_rw_t` 放在前一页的最末尾，修复前读出来是 `nil`。另一条在 16 字节后面放上别的内容，确认没有被读成类的亲属。第三条读运行时自己的一个类，在 `libgmalloc` 下跑才等于第一条：

```bash
swift build --build-tests
DYLD_INSERT_LIBRARIES=/usr/lib/libgmalloc.dylib swift test --skip-build --filter RealizedClassDataTests
```
