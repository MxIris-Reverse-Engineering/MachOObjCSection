# objc-section 使用指南

- **对应提案**: [0002](../Evolutions/0002-objc-machofile-genericization-and-cli.md)（dump / interface）、[0006](../Evolutions/0006-objc-api-diff-and-evolution.md)（snapshot / diff / evolution）、[0007](../Evolutions/0007-dump-sections-spelling-and-empty-diagnostics.md)（`--sections` 写法与空结果诊断）、[0009](../Evolutions/0009-objc-section-release-automation.md)（预编译二进制）、[0014](../Evolutions/0014-host-supplied-classes.md)（由宿主补充的类，库调用方）、[0015](../Evolutions/0015-objc-evolution-interface.md)（合并多个版本、带演进标注的头文件，库调用方）、[0016](../Evolutions/0016-objc-evolution-image-groups.md)（几个 image 当作一个 API 面，库调用方）、[0018](../Evolutions/0018-objc-exported-declarations-only.md)（只打印导出的声明，库调用方）、[0020](../Evolutions/0020-objc-comment-structure-marking.md)（给注释标出种类和各段的角色，库调用方）、RuntimeViewer 的索引瘦身提案 `0127-index-memory-slimming`（索引只留记录、成员打印时才解析，库调用方）、RuntimeViewer 的提案 `cplusplus-records-from-objc-encodings`（类型编码里的 C++ 记录与只打印成员，库调用方）
- **最后更新**: 2026-12-17

这份文档写给两类人：用 `objc-section` 命令行导出 ObjC 头的人，以及直接调用
`ObjCInterfaceIndexer` / `ObjCInterfaceBuilder` 处理磁盘上二进制的人。

**从 API 签名和 `--help` 里看不出来、但踩了就出错的东西全在「必须知道的六件事」一节**，
其余部分是常规用法说明。

## 它能做什么

在 0002 之前，索引层只接受 `MachOImage` —— 也就是**已经加载进当前进程的镜像**。这意味着
只能分析本机架构、本平台、且能成功 `dlopen` 的东西。0002 之后，同一套索引与渲染代码也接受
`MachOFile`，于是：

- 在 x86_64 机器上分析 arm64e 的二进制；
- 在 macOS 上分析 iOS / watchOS 的二进制；
- 分析签名不匹配、依赖缺失、故意损坏的样本；
- 在 CI 里跑接口 diff、批量导出头文件，不需要先把目标加载进进程。

`objc-section` 就是这个能力的命令行门面。

## 安装与构建

objc-section 已并入 MachOSwiftSection，成为 `swift-section objc`，本仓库不再发布它。0.8.106 起到 0.8.204 为止的
[GitHub Release](https://github.com/MxIris-Reverse-Engineering/MachOObjCSection/releases)
附带 `objc-section-macos-universal.zip`（Apple Silicon 与 Intel 通用），解压即用。二进制只做了
ad-hoc 签名、没有公证，用浏览器下载的副本如果被 macOS 拦下，执行
`xattr -d com.apple.quarantine objc-section`。

之后的版本只有 tag，没有预编译二进制，从源码构建（Xcode 26.0 / Swift 6.2 起）：

```bash
swift build -c release --product objc-section
.build/release/objc-section --help
```

## 五个子命令

```bash
# 导出整个二进制的所有 ObjC 声明
objc-section dump <file>

# 只导出一个类 / 协议 / 分类 / struct / union
objc-section interface <name> <file>

# 把一个二进制的 ObjC API 冻结成 baseline 快照（JSON）
objc-section snapshot <file> --label 26.0 -o baseline.json

# 比对两个二进制（或快照）的 ObjC API
objc-section diff <old> <new>

# 跨 N ≥ 2 个版本追踪每个声明的生命线
objc-section evolution <v1> <v2> <v3> --labels 17.0,18.0,26.0
```

`dump` 是默认子命令，所以 `objc-section <file>` 等价于 `objc-section dump <file>`。

### snapshot / diff / evolution（0006）

三个命令的输入互通：`diff` 与 `evolution` 的每个输入既可以是 Mach-O / fat 二进制 /
dyld shared cache，也可以是 `snapshot` 产出的 JSON——按首个非空白字节是否为 `{`
自动识别，二进制会现场索引并冻结。跨 OS 版本追踪系统框架的典型用法：

```bash
# 每个 OS 版本落一份 baseline（索引是瓶颈，比对是毫秒级）
objc-section snapshot 15.5/dyld_shared_cache_arm64e --dyld-shared-cache -n CoreLocation \
    --label 15.5 -o CoreLocation-15.5.json

# 之后比对不再需要原 cache
objc-section diff CoreLocation-15.5.json CoreLocation-26.5.json
objc-section evolution CoreLocation-*.json --summary-only
```

| 选项（diff / evolution 通用） | 作用 |
|---|---|
| `--summary-only` | 只打印结论（diff：breaking 判定行；evolution：转换摘要段） |
| `--json` | 输出结构化 JSON 而不是文本报告（与 `--summary-only` 互斥） |
| `--fail-on-breaking` | 存在 API-breaking 变更时以非零码退出，供 CI 门禁 |
| `-o, --output-path <path>` | 写入文件而不是 stdout（进度与日志一律走 stderr） |
| `--labels a,b,c` | 仅 evolution：版本轴标签，数量必须等于输入数；缺省取快照的 provenance label 或文件名 |

加载类选项（`--dyld-shared-cache` / `-n` / `-p` / `-a`）与 dump 相同，diff / evolution
下语义是「每个输入都是 cache，从每份里提取同一个镜像」。`snapshot` 不接受
`--uses-system-dyld-shared-cache`（系统 cache 没有可记录的稳定路径）。

### 输入：文件、cache 镜像、fat 二进制

选项与 `swift-section` 完全一致，两个工具可以互换着用同一套参数：

| 选项 | 作用 |
|---|---|
| `<file>` | Mach-O 文件路径，或 dyld shared cache 文件路径 |
| `--dyld-shared-cache` | 声明 `<file>` 是一个 cache，而不是单个 Mach-O |
| `--uses-system-dyld-shared-cache` | 用当前系统的 cache，不需要给 `<file>` |
| `-n, --cache-image-name <name>` | 按名字取 cache 里的镜像，例如 `Foundation` |
| `-p, --cache-image-path <path>` | 按完整路径取 cache 里的镜像 |
| `-a, --architecture <arch>` | fat 二进制里选哪个架构（`x86_64` / `arm64` / `arm64e`） |

fat 二进制不指定 `-a` 会报错，并把可选架构列出来。

### 筛选与输出

| 选项 | 作用 |
|---|---|
| `-s, --sections <kinds>` | 只导出某几类，**逗号分隔**：`--sections classes,protocols`。可选值 `classes` `protocols` `categories` `structs` `unions` |
| `-f, --filter <text>` | 只导出名字包含该文本的声明（不区分大小写） |
| `-o, --output-path <path>` | 写入文件而不是打印到 stdout |
| `-c, --color-scheme <scheme>` | 终端着色：`none`（默认）/ `light` / `dark` |
| `-v, --verbose` | 把索引进度打到 stderr（stdout 仍然只有声明本身） |

`interface` 子命令额外有 `--kind`，用来消歧一个同时是类名又是 struct 名的名字。
不给 `--kind` 时按 `classes → protocols → categories → structs → unions` 的顺序找第一个命中的。

### 十个生成开关

全部默认关闭 —— 不加任何开关时，输出就是元数据的原样，不删也不注释。

| 开关 | 作用 |
|---|---|
| `--strip-protocol-conformance` | 去掉所遵循协议声明的全部属性和方法（必需与可选，沿整条协议继承链），像手写头文件那样不重复声明；`<Protocol, …>` 列表保留 |
| `--strip-overrides` | 去掉只是覆写超类的成员（**文件模式下会剥得更少，见下文**） |
| `--strip-synthesized-ivars` | 去掉 `@property` 合成的 ivar |
| `--strip-synthesized-methods` | 去掉 `@property` 合成的 getter / setter |
| `--strip-ctor-method` | 去掉 `.cxx_construct` |
| `--strip-dtor-method` | 去掉 `.cxx_destruct` |
| `--emit-ivar-offsets` | 每个 ivar 后面加偏移注释 |
| `--emit-property-attributes` | 每个属性后面加原始 attribute 串 |
| `--emit-method-imp-addresses` | 每个方法后面加 `// IMP: 0x…` |
| `--emit-property-accessor-addresses` | 每个属性后面加 getter / setter 的 IMP 地址 |

协议声明的方法没有实现，`--emit-method-imp-addresses` 给它们写 `// IMP: <invalid 0x0>`。合并上游 0.10.0 之前，relative 格式的方法列表把空的 imp 读成 imp 字段自己的位置，打出来的是一个看起来正常、其实不指向任何代码的地址。

库里还有第十一个开关 `printExportedDeclarationsOnly`，命令行没有对应的 flag，见下文
[库调用方：只打印导出的声明](#库调用方只打印导出的声明)。

### 注释模板

```bash
# 把 C 基本类型换成别的拼写，可重复
objc-section dump Foo --c-type-replacement "long long=NSInteger" --c-type-replacement double=CGFloat

# 成套替换，之后可以再用单条覆盖其中某一项
objc-section dump Foo --c-type-preset foundation

# 改 ivar 偏移注释的措辞与进制（都会自动打开 --emit-ivar-offsets）
objc-section dump Foo --ivar-offset-template 'ivar @ ${offset}' --ivar-offset-decimal
```

C 类型两种拼写都收：源码里的写法（`unsigned long long`，shell 里要加引号）和驼峰写法（`ulongLong`）。
写错类型名会直接报错并列出所有支持的名字，不会静默忽略。

`--c-type-preset` 有三套：`stdint`（换成 `uint32_t` 这类）、`foundation`（换成 `NSInteger` / `CGFloat`）、
`mixed`（整数用 stdint、长整型和浮点用 Foundation）。

## 必须知道的六件事

下面四条都是「从签名和帮助文本里看不出来、但会让你对着一份看起来正常的输出得出错误结论」的东西。

### 一、文件模式下超类链会截断，`--strip-overrides` 因此剥得更少

`--strip-overrides` 靠超类链工作：它把每一级超类声明过的成员收集起来，从当前类里减掉。
而超类链能走多远，两种模式不一样：

- **镜像模式**（`MachOImage`，进程内）：所有依赖都已经映射进进程，链一路走到根类。
- **文件模式**（`MachOFile`，磁盘上）：只能在**同一个 dyld shared cache 内部**跨二进制走。
  一个独立的 dylib，它的超类若定义在别的二进制里，链就在那里停住。
  同一个文件里的超类能走到，以 bind 引用自己导出的类时也一样（`-interposable` 链接的文件，
  比如 iOS 26 及更早的模拟器 runtime 的框架）；2026-10-08 之前这种父类会让链在这里就停住。

后果很具体：一个继承 `NSObject` 的类，用独立文件分析时，超类链长度是 1（只有它自己），
`--strip-overrides` 于是一个继承来的成员都剥不掉，输出里会留着 `init`、`dealloc` 这类东西。
这**不是 bug**，是文件模式的固有限制 —— 要跨二进制解析超类，需要一整套镜像搜索与依赖解析机制，
不在本库范围内。

需要完整超类链时，要么分析 cache 里的镜像（cache 内部可以跨），要么走镜像模式。

### 二、`classRWData` / `hasRWPointer` 不在泛型接口上

这两个只有 `MachOImage` 版本，而且是对的：RW data 是 ObjC runtime 在 realize class 时才写进去的，
磁盘上的文件里根本不存在这段数据。

所以 `ObjCMetadataSource` 协议**故意不暴露它们**。泛型化它们只会造出一个「文件模式下永远返回 nil」
的假接口，比没有更糟。需要它们的调用方继续走 `MachOImage` 专属路径：

```swift
// 这样写，不要指望泛型代码能拿到 RW data
if let rwData = objcClass.classRWData(in: machOImage) { … }
```

### 三、分析 dyld shared cache 需要 MachOKit 0.52.101 及以上

**这一条现在只是版本下限，不是限制。** 记在这里是因为如果依赖被降级，症状很隐蔽：不报错，
只是输出里悄悄少掉一半内容。

用 MachOKit 0.52.100 及更早版本从 **macOS 26** 的 cache 里取镜像时，类的 ivar 能读出来，但
**方法、属性、协议列表全是空的**：

```
@interface NSFileManager : NSObject {
    id<NSFileManagerDelegate> _delegate;
    …
}
@end     ← 方法和属性本该在这里，而且不会有任何报错
```

原因：cache 里的方法列表被 Apple 提取到共享的 relative list list 中，按「objc image index」索引，
而拿到这个 index 要在 `ObjCHeaderOptimizationRO` 的 3163 条记录里按 header 偏移找到自己那条。
比对时的偏移换算基准取错了 —— 用的是**找到 objc optimization 结构的那个子 cache**，而镜像本身在
**另一个子 cache** 里（这份 cache 有 12 个子 cache，optimization 在 `.03.dyldreadonly`，
Foundation 在 `.01`）。基准不同则永不匹配，index 为 nil，所有按 index 取的列表都落空。

修复来自上游 [p-x9/MachOKit#310](https://github.com/p-x9/MachOKit/pull/310)，
已随 MachOKit fork 的 **0.52.101** 发布，本项目已经依赖该版本。实测 `NSFileManager` 从 5 行
变成 132 行完整接口。

这个缺陷从 MachOKit 0.23.0 起就在代码里，但只有 macOS 26 这种子 cache 布局才触发它 ——
macOS 15 及更早的 cache 在旧版本上也是正常的，所以「以前能用」不构成依赖可以不升的理由。

同一种布局还让本库自己漏过一次，症状也一样不报错：2026-10-13 之前，从 **macOS 26.4 起**的 cache
里读被别的镜像加过 category 的类（NSView、NSWindow、NSString 等）时，**实例属性和协议列表是空的**，
方法照常。那几张表在 `.dylddata` 文件里，而读取器只在镜像 header 所在的文件里找。详见
[实现说明](../Internal/RelativeListsAcrossSubCacheFiles.md)。

### 四、纯 Swift 类的 ivar 记录两种模式对不上

编译器为纯 Swift 类（名字形如 `_TtC8ModuleName9TypeName`）生成的 ObjC 兼容记录里，
`ivar_t.offset` 指向的变量可能是空的，等运行时才填。两种模式都读到 0，偏移注释写 `offset: unknown`；
0.10.107 及之前，文件模式会读到不相干的字节，印出一个假偏移。
个别 ivar 在镜像模式下会因为读不到偏移而被整条丢掉，两边的 ivar 条数因此也可能不同。

这来自底层 `ObjCIvarProtocol` 的两版实现，不是本层引入的。带 `@objc(ExplicitName)` 的 Swift 类
走的是普通 ObjC ivar 记录，不受影响。

自己读 `offset` 的调用方，不要把 0 当准数用。

### 五、baseline 快照跨工具版本不通用 —— formatVersion 契约

`snapshot` 产出的 JSON 带一个 `formatVersion` 头（当前 = 1）。快照里的键格局
（`method:-…`、`attr:…`、`adopts:…` 这些命名空间字符串）就是事实上的持久化格式，
键格局一变，旧 baseline 与新工具比出来的结果会**静默错误**——所以工具在解码时严格校验
版本号：不相等直接报错（`Unsupported ObjC API snapshot format version …`），
要求用当前版本的工具重新生成 baseline。

这不是缺陷而是设计：一个显式报错换掉一类无声的误报。把 baseline 存进 git 时，
建议在文件名或目录里带上生成时的 OS 版本，重新生成的成本只是一次索引。

另外两条 diff 结果的解读须知：

- **ivar 的纯布局变化不可见**：offset 刻意不参与比较（non-fragile ABI 下由运行时滑动，
  且一处中插会级联报其后所有 ivar）。ivar 的类型变化仍然可见。
- **判定分不出公开 API 与私有实现**：ObjC 无访问控制，私有 selector 的重命名同样报
  API-breaking，需要自行结合语义判断。
- **协议新采纳另一个协议可能报 API-breaking**：`@protocol P <Q>` 让 P 的实现方也得实现 Q 的
  必选成员，所以只要展开后 Q 带来了 P 原先不要求的必选成员，就和给 P 直接加必选成员一样判为
  breaking；被采纳的协议不在快照里、无法展开时也按 breaking 处理。类和 category 新采纳协议仍是兼容改动。

### 六、dump 的空结果只写 stderr，不改退出码

`dump` 一个声明都没导出时，会往 **stderr** 写一行说明是哪种「空」，**退出码仍然是 0**：

| stderr | 含义 |
|---|---|
| `no Objective-C metadata found in <image>` | 整个索引是空的 —— 这个二进制里没有 ObjC 内容 |
| `no <kind> found in <image>` | 你用 `--sections` 点名的某一类在这个二进制里为空（逐类一行） |
| `--filter '<text>' matched none of the <N> declarations in <image>` | 索引里有 N 个声明，但没有一个匹配 `--filter` |

第一条与第二条互斥：整个索引为空时只报第一条，不会再逐类重复。默认（不给 `--sections`）
时不报第二条 —— 否则每次 dump 一个纯 Swift 二进制都会为你从没点名过的类别刷屏。

**退出码不变是有意的**：这是诊断信息，不是失败，不该让任何既有脚本或 CI 因此变红。
需要门禁的场景走 `diff --fail-on-breaking` 那条专用通道。

在这之前，「二进制里没有 ObjC」「点名的类别为空」「filter 没匹配上」三种情况的输出
逐字节相同 —— stdout 空、stderr 空、退出码 0 —— 分不出是真没有还是读失败了。

## 库调用方：泛型参数是推断出来的

`ObjCInterfaceIndexer` 和 `ObjCInterfaceBuilder` 现在带一个泛型参数，但**调用点不用改**：

```swift
// 镜像模式，和 0002 之前一模一样
let indexer = ObjCInterfaceIndexer(machO: image, imagePath: image.imagePath)

// 文件模式，只是换了一个实参
let indexer = ObjCInterfaceIndexer(machO: machOFile, imagePath: machOFile.imagePath)
```

**唯一要改的是显式写出类型名的地方** —— 变量类型标注、函数返回类型、存储属性类型：

```swift
// 改前
private var indexer: ObjCInterfaceIndexer
func makeIndexer() -> ObjCInterfaceIndexer

// 改后
private var indexer: ObjCInterfaceIndexer<MachOImage>
func makeIndexer() -> ObjCInterfaceIndexer<MachOImage>
```

## 库调用方：索引只留记录，成员打印时才解析

2026-12-09 起（RuntimeViewer 提案 `0127-index-memory-slimming`「索引瘦身」），索引器在 `prepare()` 之后
只留每个类、协议、category 的[索引记录](../Glossary.md#index-record索引记录)：名字、读它用的元数据、父类名与
协议名，不再常驻任何成员。原来的 `ObjCClassGroup` 等四个元组与返回它们的查询已删除，换成：

| 原来 | 现在 |
|---|---|
| `classGroup(forName:)?.objcClass`、`.info.first?.superClassName` 之类只为列出与建关系的读取 | `classRecord(forName:)`（`objcClass`、`superclassName`、`adoptedProtocolNames`、`isSwiftStable`） |
| `classGroup(forName:)?.info`（类自身加超类链） | `classInfoChain(forName:in:)` |
| `classGroup(forName:)?.info.map(\.name)` | `superclassNames(ofClassNamed:)`（不解析成员） |
| `suppliedClassGroup(forName:)` | `suppliedClassRecord(forName:)`、`suppliedClassInfoChain(forName:in:)` |
| `protocolGroup(forName:)` | `protocolRecord(forName:)`、`protocolInfo(forName:in:)` |
| `categoryGroup(forName:)` | `categoryRecord(forName:)`、`categoryInfo(forName:in:)` |

下面几条在签名里看不出来：

- **每次取 info 都是现解析。** `classInfoChain(forName:in:)` 等入口每调一次就用 `.recursive` 解析一遍，
  类还要连整条超类链。只为名字、父类名、协议名去取 info 是白费，读记录或 `superclassNames(ofClassNamed:)`。
- **批量打印要自己建 `ObjCResolutionSession`。** 循环里逐个打印一个镜像的类而不带会话，每个类都重新解析
  `NSObject` 这类公共超类，整轮慢得多（RuntimeViewer 实测逐个打印 AppKit 全部 ObjC 声明，不带会话比改前多约 75%）。
  建一个会话、传给 `ObjCInterfaceBuilder` 各打印方法的 `session:` 或索引器的 `in:`，批次结束就放掉。索引器
  自己不留任何缓存；会话也不留被打印的类自身，只留超类与协议。文件模式下带不带会话输出相同；镜像模式下见下面
  「打印那一刻的运行时状态」一条。
- **会话可以跨任务共用，不要跨批次长留。** 它加锁，同一镜像并发打印的几个任务可以共用一个。可它装着这一批
  解析过的全部超类与协议，长留就把按需解析省下的内存又装了回去。
- **镜像模式下读到的是打印那一刻的运行时状态。** Swift 运行时第一次初始化布局要到运行时才定的 Swift 类时，会就地
  改写它的 ivar 列表与偏移；以前头文件反映的是 `prepare()` 那一刻，现在是打印那一刻。所以同一进程里前后两次打印
  这类类可能不同（偏移从 0 或占位值变成真实值，读不出类型的 ivar 消失），两个依赖「打印两遍逐字节相同」的比较
  （例如内容区与另一时刻建的语料）可能对不上。同一会话里先解析的那份超类胜出：一轮里运行时后来才改写的超类，在它的子类里仍按先前那份打印，单独打印这个超类
  时读的却是改写后的，所以一轮内部也不保证处处一致。文件模式读的
  是磁盘上的字节，不受影响；要稳定可复现的输出，就读文件。
- **`machO` 要在索引器被查询期间一直可读。** 按需解析会回去读它，不只是 `prepare()` 时读一次：文件模式下
  别提前关掉或放掉 `MachOFile` 背后的映射，镜像模式下别卸载镜像。

## 库调用方：查子类与采纳者

创建索引器时传 `recordsRelationships: true`，`prepare()` 之后从 `relationshipTable` 取这个镜像的[关系表](../Glossary.md#objcrelationshiptable关系表)；不传就是 `nil`，也不多花时间和内存。用法见 README 的 ObjCIndexing 一节，下面几条在签名里看不出来：

- **一张表只说自己镜像的事。** `directSubclasses(ofClassNamed:)` 的参数可以是任何镜像的类，答案只有本镜像声明的子类。跨镜像要自己逐张问；还要并上 Swift 元数据的，用 MachOSwiftSection 的 `TypeRelationships`。
- **分类加上的采纳，`imagePath` 是分类所在的镜像。** 被扩展的类可以在别的镜像里，所以 `adopters(ofProtocolNamed:)` 给出的类不一定在 `classNames` 里。
- **`adoptedProtocolNames(ofClassNamed:)` 不含分类加上的协议**，`adopters(ofProtocolNamed:)` 两种都有。只要本镜像的分类加上的，用 `categoryAdoptedProtocolNames(ofClassNamed:)`，参数可以是任何镜像的类，`categoryAdopterNames` 列出有哪些类；单独的文件里，别的镜像的 Swift 类以分类绑定的符号（`_$s…CN`）出现，不是 runtime 名。同一镜像里的分类多半已被链接器并进类，要到 `adoptedProtocolNames(ofClassNamed:)` 里找。
- **`categoryNames(ofClassNamed:)` 列出本镜像加在一个类上的全部分类**，包括没有采纳协议的；`categorizedClassNames` 给出有哪些类，类名的写法与上一条相同。
- **协议表列的是镜像带着的协议。** 编译时见过声明就会带一份，不代表协议是这个镜像定义的。
- **越过镜像的父类链能走多远看读法。** 已加载的镜像与 dyld cache 里的镜像能读到根类；单独的文件只有紧挨着的那一层。

## 库调用方：没有 class object 的类由宿主补充

带 ObjC 祖先的 Swift 类里有三种不在 `__objc_classlist`：泛型类，以及经 `__objc_stublist`
注册的类（超类在开了 library evolution 的别的模块里，或超类是泛型）。索引器只遍历类列表，
看不到它们；它们的 `class_ro_t` 要读 Swift metadata 才找得到，本库不读，由宿主
（MachOSwiftSection）算好后经 `init(machO:imagePath:suppliedClasses:recordsRelationships:eventHandler:)` 传进来，
术语见[补充类](../Glossary.md#supplied-class补充类)。命令行不接这个入口。下面几条在签名里看不出来：

- **偏移约定与 `ObjCClassRODataProtocol.offset` 相同。** 独立二进制是 slice 内的文件偏移，
  dyld cache 里的镜像是「未滑动地址减 `sharedRegionStart`」，`MachOImage` 是到镜像 header
  的距离。传错约定不会报错，只会读不出（被跳过）或读成别的数据。
- **跳过不报错。** 名字为空、名字已被占用（class object 优先，补充类之间先到先得）、偏移处读不出
  `class_ro_t` 的补充类都被静默跳过，`prepare()` 之后 `suppliedClassRecord(forName:)` 返回
  `nil` 就是被跳过了。进度事件的总数在开始时只去掉空名字和重名的，所以宿主传错时
  `currentCount` 到不了 `totalCount`。
- **两套查询入口分工。** 补充类进 `classNames`、事件、渲染与 API snapshot，但
  `classRecord(forName:)` 与 `classInfoChain(forName:in:)` 对它返回 `nil`（`ObjCClassRecord` 要求一个
  class object），要用 `suppliedClassRecord(forName:)` 与 `suppliedClassInfoChain(forName:in:)`。只认
  `classRecord` 的下游代码会把补充类当成不存在；`superclassNames(ofClassNamed:)` 两种都认。
- **名字原样使用，超类链按名字接。** 不读 RO 的 `name`（泛型模板里是 NULL）；超类链只在
  本索引里按名字接，遇到本镜像之外的名字即停，所以超类在别的镜像时 `stripOverrides`
  剥不到继承来的成员，镜像模式也一样。
- **偏移未知的 ivar 的 `offset` 是 0，不是真实偏移。** 泛型类模板的 ivar 偏移由运行时按特化填，
  这些 ivar 列在 `ObjCSuppliedClassRecord.ivarNamesWithUnknownOffset` 里；渲染时偏移注释写 `offset: unknown`，
  不经过 `ivarOffsetCommentBuilder`。自己读 `ObjCClassInfo.ivars` 的调用方要先查这个集合。
  不是补充类的也一样：除 `isa` 外，`offset` 为 0 就是未知，渲染同样写 `offset: unknown`。Swift 类里，
  前面有大小不定的字段（例如 `UUID`）时，编译器写不出后面字段的偏移，要等运行时填。
- **超类在别的模块里的类，category 要靠 `classStubOffset` 归位。** 超类在开了 library
  evolution 的别的模块里时，Swift 把类的 `@objc` 扩展编成 category，`cls` 指向 class stub
  （`__objc_stublist` 条目里存的地址，即 stub 的 isa 字，`CMs` 符号所在处）。给了这个偏移，
  这些 category 就记在补充类的名字下，`targetIsSwiftStable` 为 `true`；不给，strip 过的
  二进制里它们会被整个丢掉。
- **超类是泛型的类，要用运行时名字补充。** 这种类也登记在 `__objc_stublist`，但它的 category
  在 `__objc_catlist` 里，`cls` 指向类自己的 metadata 而不是 stub（它的 stub 只有私有符号
  `CMt`，没有 `CMs`）。所以这些 category 按 `class_ro_t` 里的名字（`_TtC…`）归位，strip 过
  也一样，`classStubOffset` 用不上；补充类换了别的写法，类和它的 category 就分在两个名字下。

## 库调用方：宿主给的 Swift 导入标注

头文件里有些宏只影响 Swift 怎么导入类、协议与成员——`NS_SWIFT_NAME(...)` 与 `NS_REFINED_FOR_SWIFT`——二进制不留
它们的痕迹。宿主有两个来源：读得到 Swift 一侧的（RuntimeViewer 借 MachOSwiftSection）能推出成员的
`NS_REFINED_FOR_SWIFT`；`ObjCTypeIndexing` 从本机 SDK 的 API notes 读出两种宏（见下一小节）。两者都经
`ObjCSwiftImportNotes` 交给类、协议与 category 的入口（`classInterface` / `protocolInterface` /
`categoryInterface` 与它们的 `marked…` 版本的 `swiftImportNotes:` 参数），渲染时打成宏，两份标注用
`merging(_:)` 合并。术语见 [Swift 导入标注](../Glossary.md#swift-import-notesswift-导入标注)。本库的 `objc-section`
命令行不接这个入口；MachOSwiftSection 的 `swift-section objc interface --mark-sdk-swift-names` 接。

```swift
var notes = ObjCSwiftImportNotes()
notes.declarationNote = .init(swiftName: "SHPresentation")
notes[.property(name: "settings")] = .init(isRefinedForSwift: true)
notes[.method(selector: "isHostingSceneLayer:")] = .init(isRefinedForSwift: true, swiftName: "isHosting(_:)")
let header = builder.classInterface(named: "SHScenePresentation", swiftImportNotes: notes)
// NS_SWIFT_NAME(SHPresentation)
// @interface SHScenePresentation : NSObject
// @property (nonatomic, strong) SHScenePresentationSettings *settings NS_REFINED_FOR_SWIFT;
// - (BOOL)isHostingSceneLayer:(id)isHostingSceneLayer NS_SWIFT_NAME(isHosting(_:)) NS_REFINED_FOR_SWIFT;
```

- **键照 API notes。** 方法按 selector 加是否类方法，属性按名字加是否类属性；两者的默认都是实例成员。
  类属性的标注不会落到同名的实例属性上，实例方法的标注也不会落到同名的类方法上。
- **成员的宏打在分号前，注释在后。** `NS_SWIFT_NAME(...)` 在前、`NS_REFINED_FOR_SWIFT` 在后，照 Apple 头文件
  的写法；开着 IMP、属性特性之类的注释开关时是 `… NS_REFINED_FOR_SWIFT; // IMP: …`。
- **类与协议本身的标注（`declarationNote`）单独一行，在 `@interface` / `@protocol` 上面。** category
  不是类的声明，它的渲染不打类本身的标注，只打成员的。只标在 `@property` 那一行：属性的 getter / setter 方法行
  不跟着打，要标它们得另给方法的标注。
- **对不上的标注静默不打。** 类里没有的成员、被开关剥掉的成员、两个属性都没设的标注都什么也不打，
  输出与不传时逐字一致。
- **不是可选内容。** 宏不受 `ObjCGenerationOptions` 的开关管，标记渲染里不加 `VisibilityRegion`，
  所以同一份标注下，标记渲染的投影与普通渲染照旧逐字一致——RuntimeViewer 的 Find 语料与显示要传同一份标注。

### 从 SDK 的 API notes 取标注

`ObjCTypeIndexing`（只在 macOS 上有内容）借 [swift-type-indexing](https://github.com/MxIris-Reverse-Engineering/swift-type-indexing)
读本机开发者目录里 SDK 的 `.apinotes`：

```swift
import ObjCTypeIndexing
import TypeIndexing

let typeDatabase = TypeDatabase(platform: .macOS)            // Mac Catalyst 的 UIKit 用 .macCatalyst
try await typeDatabase.index(dependencies: [], moduleFilter: { _ in false })   // 只读 API notes
let notes = await ObjCSwiftImportNotes(apiNotesForClassNamed: "PKDrawing", in: typeDatabase)
// notes.declarationNote == .init(swiftName: "PKDrawingReference")
```

- `SwiftName` 成为 `NS_SWIFT_NAME(...)`，`SwiftPrivate: true` 成为 `NS_REFINED_FOR_SWIFT`；只认这两个属性，nullability
  等其余 API notes 属性不打。
- 协议用 `ObjCSwiftImportNotes(apiNotesForProtocolNamed:in:)`；category 的成员标注取它所扩展的类的。
- 同一个 `TypeDatabase` 还能把这个镜像的 ObjC 元数据当成私有类型的归属来源：`ObjCDeclaredTypeNames(machO:imagePath:)`
  传给 `index(dependencies:moduleFilter:)`。

## 库调用方：只打印导出的声明

`ObjCGenerationOptions.printExportedDeclarationsOnly`（可见性选项 `objc.printExportedDeclarationsOnly`）打开后，
`ObjCInterfaceBuilder` 去掉镜像确定没有导出的东西；宿主不经打印、想直接给类列表打标时，`prepare()` 之后问
`ObjCInterfaceIndexer.exportStatus(ofClassNamed:)`。「导出」指 export trie 里有符号落在它的位置上，是链接层面的
事实，不是访问级别，术语见 [ObjCExportStatus](../Glossary.md#objcexportstatus导出状态)。下面几条在签名里看不出来：

- **只按「确定未导出」动手。** 只有 `notExported` 会让东西消失。镜像没有导出信息（`imageHasNoExportInformation`）时
  什么都不去掉；方法、属性、协议、C struct / union 没有自己的导出符号，永远保留。宿主打标同样只认
  `isDefinitelyNotExported`。
- **`nil` 不是「未导出」。** `exportStatus(ofClassNamed:)` 对本镜像类列表里没有的名字返回 `nil`：别的镜像的类
  （Foundation 问 `NSArray`，它归 CoreFoundation 导出），以及宿主补充的类（没有类对象可判）。`nil` 一律当作没有证据。
- **未导出的类打印成空串，不是 `nil`。** `classInterface(named:options:…)` 开着这个开关时，对未导出的类返回空的
  `SemanticString`；`nil` 仍只表示镜像里没有这个类。宿主据此显示占位说明、批量导出时跳过它。
- **类别跟着目标类走。** 目标类是本镜像列出的类、且未导出时，整个类别打印成空串；目标类在别的镜像时整个保留。
  系统框架里几乎碰不到前一种：链接器默认把同一镜像里加在本镜像类上的类别并进类本身。
- **Swift 类按类型元数据判，与 MachOSwiftSection 一致。** 没有 ObjC 祖先的 Swift 类没有 `_OBJC_CLASS_$_` 符号，
  判断看类对象上的 `$s…CN`，结论与 MachOSwiftSection 对同一个类型的 `exportStatus` 相同（macOS 27.2 上 977 个
  Swift 类逐个核对过）。
- **Swift 类的 ivar 基本都会消失。** ivar 看偏移变量有没有导出，Swift 的偏移变量是字段偏移 `$s…Wvd`，苹果的 Swift
  框架几乎不导出它（SwiftUI 0 个）。用 `@objc @implementation` 写的 ObjC 类也一样，AppKit 例外地导出了其中一些。
- **标记模式投影后与普通打印逐字一致。** `markedClassInterface` / `markedCategoryInterface` 把被去掉的部分照常打印、
  标上「开关关着才可见」；被排除的整个类或类别在开关打开时投影出来恰好是空串，连换行也没有。
- **ivar 的结论在打印时才读。** `prepare()` 只为类算结论；ivar 要再读一遍类的 ivar 列表，由打印器只为正在打印的
  那个类读。要逐个 ivar 结论的宿主，用事实层的 `ObjCExportIndex.exportStatus(ofIvarOffsetVariableAt:)` 配合
  `ObjCMetadataSource.objcIvarOffsetVariableOffsets(of:)`。按名字查的 `ObjCExportIndex.exportStatus(ofClassNamed:)` /
  `exportStatus(ofIvarNamed:inClassNamed:)` 已 deprecated，它们只认 clang 的拼法，会把上两条里的 Swift 类与 ivar 判成未导出。

## 库调用方：标出注释的结构

宿主要把注释画成标签（RuntimeViewer 的 SourceEditor 面板）、又不想解析注释文本时，用
`ObjCInterfaceBuilder(indexer:machO:marksCommentStructure: true)` 建 builder。它渲染的每条注释都标出是哪一种、每一段
是什么，术语见 [comment structure marking](../Glossary.md#comment-structure-marking注释结构标记)。直接调用渲染器的，设
`ObjCRenderingContext.marksCommentStructure`。读回的方法：

```swift
let builder = ObjCInterfaceBuilder(indexer: indexer, machO: machO, marksCommentStructure: true)
if let printed = builder.classInterface(named: "NSView", options: options) {
    let (text, annotations) = printed.frozen().separatingAnnotationRegions()
    for (regionIndex, region) in annotations.regions.enumerated() where region.kind == .impAddress {
        let value = annotations.segments(inRegionAt: regionIndex).first { $0.role == .value }
        // The utf8Offset and utf8Length of region and value count bytes of text.
    }
}
```

| kind | 注释 | 各段 |
|---|---|---|
| `impAddress` | `// IMP: 0x1A2B`、`// getter IMP: …`、`// setter IMP: …` | marker、label、separator、value |
| `ivarOffset` | `// offset: 8` | marker、label、separator、value |
| `ivarOffsetUnknown` | `// offset: unknown` | marker、label、separator、value |
| `propertySynthesis` | `// @synthesize width = _width`、`// @synthesize width` | marker、label、separator、name，后者到此为止，前者再接 separator、value |
| `propertyDynamic` | `// @dynamic width` | marker、label、separator、name |
| `typeNote` | `/* block */`、`/* function pointer */` | marker、text、marker |
| `note` | 宿主补充的类上方那行说明 | marker、text |

`note` 是 swift-semantic-string 自带的、与 MachOSwiftSection 共用的 kind，其余六个由 `ObjCDeclarationRendering` 扩展到
`AnnotationRegion.Kind` 上；角色是 swift-semantic-string 的 `AnnotationSegment.Role`。下面几条在签名里看不出来：

- **标注版要先冻结再分离，不能直接显示。** 分离之前，标记写在原子的 identifier 里，注释也拆成了几片原子；
  `separatingAnnotationRegions()` 去掉标记、把同一条注释的片并回去。分离出的 `text` 与不开开关时冻结的结果完全相等，
  span 也一个不差，所以拿它显示、导出、搜索都与今天一样。
- **范围是 UTF-8 字节。** 表里的 `utf8Offset` / `utf8Length` 数的是 `text` 的 UTF-8 字节，交给 AppKit 之类按 UTF-16
  计数的接口前要换算。
- **一条注释一个区域，从 `// ` 到最后一段。** 注释前的空格、属性行尾几条注释之间的空格都不在区域里，
  `@property … width; // @synthesize width = _width // getter IMP: 0x4550 // setter IMP: 0x4558` 读回是三个区域。
- **地址无效时，value 是 `.error` 原子。** `// IMP: <invalid 0x0>` 的 value 段是 `<invalid 0x0>`，它的语义类型是
  `.error`，不必再看文字判断地址是否有效。偏移未知同理，单独是 `ivarOffsetUnknown`，不必比较 value 是不是 `unknown`。
- **宿主自己措辞的 ivar 偏移注释按第一个 `: ` 切。** `ivarOffsetCommentBuilder` 交来的整串，第一个 `: ` 之前是 label，
  之后是 value；没有 `: ` 时整串是 value。`Transformer.ObjCIvarOffset` 自带的三个模板都切得准，其他写法退化成一个值。
- **能和标记渲染叠用。** `markedClassInterface` 这类标记渲染开着这个开关时，注释区域嵌在各自的 `VisibilityRegion`
  里；`separatingAnnotationRegions()` 与 `separatingVisibilityRegions()` 先做哪个都行，结果相同。
- **演进头文件不标。** `ObjCEvolutionInterfaceBuilder` 合并出的头文件里的位图与说明注释不受这个开关影响。

## 库调用方：成员列表与成员在头文件里的位置

`prepare()` 之后，`members(ofClassNamed:)`、`members(ofProtocolNamed:)`、`members(ofCategoryNamed:)` 给出一个声明自己的方法与属性，每个带实现的符号名（`-[NSView frame]`）与地址；没有这个声明就是 `nil`。要知道成员印在头文件的哪里，建 builder 时传 `marksMembers: true`，打印结果里每个成员的文本是一个区域，`region.kind.objcMemberIdentifier` 就是成员的 `identifier`：

```swift
let builder = ObjCInterfaceBuilder(indexer: indexer, machO: machO, marksMembers: true)
let members = indexer.members(ofClassNamed: "NSView") ?? []
let membersByIdentifier = Dictionary(uniqueKeysWithValues: members.map { ($0.identifier, $0) })
if let printed = builder.classInterface(named: "NSView", options: options) {
    let (text, annotations) = printed.frozen().separatingAnnotationRegions()
    for region in annotations.regions {
        guard let identifier = region.kind.objcMemberIdentifier, let member = membersByIdentifier[identifier] else { continue }
        // `member` is declared by the region.utf8Length bytes of `text` from region.utf8Offset on.
    }
}
```

下面几条在签名里看不出来：

- **键只在一个声明里唯一。** 同一个 selector 出现两次的，第二条带 ` #2`：链接器并进类的 category 与类各有一份实现。
- **协议的成员没有地址**，`implementations` 是空的；类的属性在别的声明里才有 accessor 时也是空的。
- **方法与属性各列各的。** 属性的 getter 与 setter 本来就是方法，所以同一个地址会在两处出现。
- **实例变量只有区域**，不在成员列表里，按键查不到它。
- **地址是未滑动的虚拟地址**；dyld cache 里的镜像，共享区的起始地址已经算在内，与 IMP 注释相同。
- **不标时输出不变**；标了要先分离区域才能显示文本，与注释标记可以同时开。

## 库调用方：把 N 个版本合并成一份带演进标注的头文件

`ObjCEvolutionInterfaceBuilder`（`ObjCInterface`）把同一个二进制 N ≥ 2 个版本的头文件按声明合并成一份：外观与
`objc dump` 相同，有变化的声明带 `// [○●●] added in 13.0` 这样的注释，传了平台名时再补上 `API_AVAILABLE` /
`API_OBSOLETED`，术语见 [evolution interface](../Glossary.md#evolution-interface演进合并头文件)。`objc-section`
命令行不提供它，把它接到命令行上的是 MachOSwiftSection 的 `swift-section objc evolution --interface`。

```swift
var builder = ObjCEvolutionInterfaceBuilder()
for (label, image) in imagesOldestFirst {
    let indexer = ObjCInterfaceIndexer(machO: image, imagePath: image.imagePath)
    try await indexer.prepare()
    builder.addVersion(indexer: indexer, machO: image, version: ObjCAPIVersionDescriptor(label: label))
}
let merged = try builder.build(availabilityPlatform: "macos")
// merged.interface 是合并后的头文件，merged.evolution 是标注依据的 ObjCAPIEvolution
```

下面几条在签名里看不出来：

- **调用顺序就是版本轴，旧的在前。** 少于两个版本时 `build` 抛 `fewerThanTwoVersions`。版本的 label 原样写进标注和可用性宏。
- **索引器要先 `prepare()`，补充类在创建索引器时传。** 与取快照的要求相同，`addVersion` 不会替你准备。
- **`addVersion` 返回后就不再引用索引器和 MachO。** 宿主可以逐个版本加载，加完就释放。builder 留下的是每个版本的快照、
  每个声明最新的渲染，以及渲染变过的那几版。在 M3 Ultra 上合并 macOS 11.0.1 到 15.0 的 8 个 AppKit：每个版本 6–8 秒，
  每加一个版本进程占用涨 25–35 MB，`build` 之后共 451 MB。
- **用 `ObjCGenerationOptions.default` 渲染，生成开关一个都不适用。** 剥掉的成员没有行可以挂标注，地址和偏移注释每版都不同。
  `cTypeReplacements` 在 `init` 里给，对每个版本都生效。
- **没有标注就是整条轴上都在、从没变过。** 加入或删掉的容器只在它那一行标注，成员不再各自标注，它们跟着容器存在。
  superclass 和采纳的协议都写在 `@interface` 那一行里，它们的变化写成那一行上方的注释行。
- **同一个容器里 identity 相同的成员只写比较的那一条。** 系统框架的类里这很常见：链接器把 category 并进类，category 所采纳
  协议的属性跟着重复好几份（[协议副本](../Glossary.md#protocol-copy协议副本)）。比较时先跳过协议副本，取类或 category 自己写的
  第一条，合并头文件写的就是这一条，写在它原来的位置。其余的里，只有不是协议副本、内容又和比较的那条不同的，才连同签名列在
  文件末尾的 identity key 冲突警告里。所以同一个镜像交两次时，正文是 `objc dump` 的输出少掉这些重复行。
- **`via <协议>` 说的是属性跟着哪个协议来去。** 一个属性在某版本只剩协议副本时，它的增删改写成
  `added in 13.0 via <NSAKLayoutItem>`：它在类里是因为采纳了这个协议，未必是新 API。NSView 的锚点就是这样——SDK 在分类里
  声明它们、标 `macos(10.11)`，那个分类不留属性记录，13.0 起才有协议副本；同名的取值方法整条轴上都在。二进制分不清这种
  情况与私有方法后来公开（`NSBezierPath.CGPath` 也是取值方法早就在、属性 14.0 才出现，SDK 就标 14.0），要下结论请对照
  取值方法那一行与 SDK 头文件。
- **可用性宏只在一个宏能说完整个生命周期时才写。** 平台名原样写进宏，label 必须是 1–3 段数字。引入后一直在：
  `API_AVAILABLE(macos(13.0))`；引入后又删掉：`API_OBSOLETED("Removed", macos(12.0.1, 13.0, 13.0))`。从轴起点就在、
  后来删掉的不写：`API_OBSOLETED` 必须带引入版本，而版本轴不知道它，这一点与 Swift 一侧的 `@available(macOS, obsoleted:)`
  不同。删了又加回的、只被修改过的也不写；ivar、采纳的协议和 superclass 从来不写；新增或删除带着 `via <协议>` 的成员也不写，
  宏会被读成 SDK 的可用性。
- **类型是内联展开的 struct 或 union 的 ivar，变化标在字段上。** 位域标志字（`struct { int _hidden : 1; … } _flags;`）
  多了一位，标注写在多出来的那个字段上（`// [○●●] added in 13.0`），让出位数的字段写自己的两边
  （`modified in 13.0: int reserved : 9; → int reserved : 8;`），删掉的字段留在它最后出现的位置。字段按名字跨版本对应，
  有自己的存在位图，只在 ivar 两次在场之间比较，不重复 ivar 本身的加入与删除。struct 那一行只留 ivar 自己的位图、增删、
  搬迁和一个不带两边的 `modified in 13.0`，所以「每条 lineage 恰好一条标注」照旧成立，字段标注是另加的。struct 的第一行或
  最后一行变了的那一版（编码去掉了 struct 的名字、数组维度变了），这一行写外壳的两边，字段用省略号代替：
  `modified in 12.0.1: struct _sFlags { … } sFlags; → struct { … } sFlags;`，字段照常逐个比较。嵌套的、字段有名字的 struct
  同样逐字段标。两种情况仍把整个 struct 压成一行当两边：某版它不是展开的 struct（换成了别的类型，或按名字引用），或者字段全都
  没有名字（按位置命名为 `x0`、`x1`……，插一个字段后面全错位）。字段标注只在合并头文件里有，`ObjCAPIEvolution` 和 lineage
  报告仍按整个 ivar 记一次 `modified`。
- **C struct 与 union 不参与追踪。** 它们放在最后，每个取自定义它的最新版本，前面一行注释说明这一点。
- **声明会在几个 image 之间搬家的，一个版本交一组 image。** 见下一节。

## 库调用方：几个 image 当作一个 API 面

AppKit 的声明这些年陆续搬进 UIFoundation、CollectionViewCore，SwiftUI 的搬进 SwiftUICore。每个版本只读一个 image 时，
搬走的报成 removed、搬来的报成 added。把每个版本的一组 image（[image 组](../Glossary.md#image-groupimage-组)）交给演进，
它们就被当作同一个 API 面来比，搬家单独记成 `ObjCImageMove`，报告写成 `> moved in 14.0: AppKit → UIFoundation`，
合并头文件写成 `// [●●●] moved in 14.0: AppKit → UIFoundation`。`objc-section` 命令行不提供这个功能。

```swift
// The lineage report: each version's images, the primary first
let evolution = try ObjCAPIEvolutionBuilder().evolution(
    ofImageGroups: [
        [ObjCAPIImageSnapshot(imageName: "AppKit", snapshot: appKit13), ObjCAPIImageSnapshot(imageName: "UIFoundation", snapshot: uiFoundation13)],
        [ObjCAPIImageSnapshot(imageName: "AppKit", snapshot: appKit14), ObjCAPIImageSnapshot(imageName: "UIFoundation", snapshot: uiFoundation14),
         ObjCAPIImageSnapshot(imageName: "CollectionViewCore", snapshot: collectionViewCore14)],
    ],
    versions: [ObjCAPIVersionDescriptor(label: "13.0"), ObjCAPIVersionDescriptor(label: "14.0")]
)
print(ObjCAPIEvolutionReporter().report(evolution))

// The merged header: one addVersion(images:version:) per version
var builder = ObjCEvolutionInterfaceBuilder()
builder.addVersion(
    images: [
        ObjCEvolutionInterfaceImage(imageName: "AppKit", indexer: appKitIndexer, machO: appKit),
        ObjCEvolutionInterfaceImage(imageName: "UIFoundation", indexer: uiFoundationIndexer, machO: uiFoundation),
    ],
    version: ObjCAPIVersionDescriptor(label: "13.0")
)
```

下面几条在签名里看不出来：

- **image 名由你给，不从快照推。** provenance 的 `binaryPath` 对 cache 里的 image 写的是 `<cache 路径> (AppKit)`，推不准。
  每个版本的 `imageNames` 由演进按组填好；单 image 演进里它是 nil，JSON 与报告都与以前逐字节相同。
- **只交这个版本里在场的 image，主 image 在前。** image 可以在轴上中途加入，还没有它的版本不交它；
  组为空就是这个版本什么都没有。组的顺序决定同名的类比较哪一份，换顺序本身不算搬家。
- **一个版本里的几个 image 怎么合并**：同名的类比较第一个 image 的那份，其余的列进 key collision 警告；同名的 category
  合成一个，成员按组顺序拼接，同一个 selector 在几个 image 里各有一份时按上一节的规则取一份，内容不同才进警告；各 image
  自带的 protocol 副本，相同的去重，不同的比较第一份、其余的进警告。警告先写保留的那份、再写被丢的，各自在后面用括号
  注明 image：`14.0 · kept: NSFoo (AppKit) · dropped: NSFoo (UIFoundation)`。
  合并头文件的渲染跟着同一套规则：类和协议取被比较的那一份，category 成员取比较时取的那个 image 的，C struct 与 union 取
  第一个定义它的 image。
- **搬家只在两侧都在场时记，成员只在换法与所属容器不同时才记。** 整个类搬走时方法不逐条记；category 拆到两个 image 后，
  换了 image 的方法单独记。protocol 不属于任何 image，从不搬家。只有搬家的成员在报告里取 `latestSignature` 显示签名。
- **搬家不影响 `hasBreakingChange`。** 旧 install name 下的符号还在不在，取决于旧 image 有没有 re-export 新 image，快照里
  没有这个事实，所以只报不判。
- **`addVersion(images:version:)` 一次交齐一个版本的全部 image。** 这几个索引器在调用期间要同时在内存里，返回后就可以释放；
  版本之间仍可加完一版就放掉。同一个 builder 不能混用两种 `addVersion`，混用时 `build` 抛
  `ObjCEvolutionInterfaceError.singleImageVersionsMixedWithImageGroups`。
- **合并头文件的开头多几行 Image group 图例。** 每个 image 一行存在位图，按它在轴上首次出现的顺序排，与报告头部相同。

## 库调用方：从别的镜像借结构体的字段名

方法与属性的类型编码不带字段名（`{CGPoint=dd}`），只有实例变量的带（`{CGPoint="x"d"y"d}`）。所以一个镜像只在
方法签名里用到的结构体，打印出来字段是 `x0`、`x1`：Foundation 的 `struct CGPoint` 是 `double x0; double x1;`，
AppKit 有 `NSView._frame` 这样的实例变量，打印的就是 `double x; double y;`。2026-12-15 起（RuntimeViewer 提案
「ObjC 结构体从整个 shared cache 借字段名」），打印列出的结构体或联合体时，只要有一个字段没名字，就按下面的顺序
找名字：

1. **本镜像实例变量里嵌套的定义。** `prepare()` 顺带收下，不用调用方做任何事。例如镜像里只有 `CGRect` 实例变量、
   `CGPoint` 只出现在方法签名里时，`CGPoint` 取 `CGRect` 里嵌着的 `x`、`y`。
2. **调用方交来的 `ObjCFieldNameIndex`。** 用别的镜像的实例变量收集，典型做法是整个 dyld shared cache：

```swift
import ObjCIndexing
import ObjCInterface

// 收一次、多处复用；本机 cache 在 Ultra 上 release 约 1.7 秒
let fieldNameIndex = ObjCFieldNameIndex(harvestingInstanceVariablesOf: FullDyldCache.host?.machOFiles() ?? [])

let builder = ObjCInterfaceBuilder(indexer: indexer, machO: foundation, fieldNameIndex: fieldNameIndex)
builder.structInterface(named: "CGPoint")   // struct CGPoint { double x; double y; }
```

不想经 builder 的，`ObjCInterfaceIndexer.structSemanticString(forName:context:fieldNameIndex:)` 与
`unionSemanticString` 也收同一个参数。

几条在签名里看不出来的规则：

- **按「结构体还是联合体、tag、内存布局」对应。** 布局不看字段名、对象的类名与 block 签名，指针指向的结构体只看
  tag；数组长度、修饰符与位宽要相同。同名而布局不同（多是 C++ 模板实例）的不借。
- **有歧义就不借。** 同一 tag 与布局在收集结果里有两套以上字段名时（例如 `unfair_lock` 有 `m_lock` 与 `_lock`），
  照旧打印 `x0`：错的名字比 `x0` 更误导。
- **整份字段一起换。** 只要有一个字段没名字，整份字段都换成借来的那一份，嵌套匿名结构体的字段名与对象类名也一并带来。
  所有字段都已有名字的定义不动；全是位域的定义本来就不列出。
- **本镜像优先。** 两处都有名字时用本镜像的，交来的结果只补本镜像没有的。
- **只改打印。** 索引器存的定义仍是编码原样，`structNames` / `unionNames`、`containsStruct(named:)`、API 快照与
  diff 都不受影响，列出哪些定义也不变。`ObjCEvolutionInterfaceBuilder` 的合并头文件只用到第 1 条，不收外来结果。
- **结果只由收集的镜像决定。** 同一份收集结果打印同一个定义，每次都一样，与镜像的读取顺序无关。

## 库调用方：类型编码里的 C++ 记录，与只打印成员

类型编码不分 C 与 C++：`std::vector<CALayer *>` 类型的实例变量编码成
`{vector<CALayer *, std::allocator<CALayer *>>=…}`，索引器照样把它列成一个 struct。2026-12-17 起
（RuntimeViewer 提案「ObjC 类型编码里的 C++ 类型并入 C++ 分组」，`cplusplus-records-from-objc-encodings`），宿主可以
问哪些记录的编码显示它是 C++，并只取它花括号之间的字段，放进自己打印的 C++ 类里：

```swift
indexer.isCPlusPlusStruct(named: "vector<CALayer *, std::allocator<CALayer *>>")  // true
indexer.isCPlusPlusUnion(named: "variant<int, float>")

let members = builder.structMembers(named: "_NUIGridArrangement")   // "\n    …;\n    …;\n"
builder.unionMembers(named: "_GLKVector3")
```

不经 builder 的，索引器上有 `structMembersSemanticString(forName:context:fieldNameIndex:)` 与
`unionMembersSemanticString`，参数与 `structSemanticString` 相同。

几条在签名里看不出来的规则：

- **只有 `true` 有意义。** 定义自身或里面任何一层（字段、数组元素、指针所指的类型、嵌套定义）有下面任一样，就判为
  C++：tag 带模板参数（含 `<`）；有名字以 `_vptr$` 开头的字段（clang 给虚表指针合成的名字）。C 写不出模板参数，也不会这样给字段起名。`false` 不说明它是 C：没有虚函数、
  也不是模板实例的 C++ 类，编码和 C 结构体一模一样。要更多依据（比如与镜像里的 C++ 符号同名），由宿主自己判断。
- **虚表指针只在带字段名的编码里认得出。** clang 只在编码实例变量这类带字段名的类型时写出 `"_vptr$<类名>"`；方法与属性
  的编码里它只是一个无名的 `^^?`，看不出来。只在方法签名里出现、又不是模板实例的 C++ 类因此判为 `false`。
- **同一 tag 的每一份拼写都参与判定。** 打印只留有名字字段最多的那份，判定却看所有列入的拼写：一份写得简略、另一份
  展开出模板字段时，照样判为 C++。
- **不改列表。** 判定只是附加的查询：`structNames` / `unionNames`、`containsStruct(named:)`、API 快照与 diff 照旧包含这些
  记录。从 C 分组里拿走它们是宿主的事。
- **成员就是定义花括号之间那几行。** `"struct <名字> {"`、成员、`"}"` 三段连起来与 `structInterface(named:)` 逐字相同，
  语义类型（可跳转的类型名等）也一样；借名（上一节）、C 类型替换与嵌套定义的展开规则都相同，参数的用法同
  `structInterface`。每个字段一行、缩进一级，以换行开头、以换行结尾，宿主照原样放进自己的花括号里即可。
- **`nil` 只表示没列出。** 名字不是本镜像列出的结构体（联合体）就是 `nil`，只嵌在别的定义里、从没作为顶层类型出现的
  tag 也是；拿结构体的名字问 `unionMembers` 同样是 `nil`。

## 不建议 conform `ObjCMetadataSource`

这个协议的预期实现者只有 `MachOFile` 和 `MachOImage` 两个，都由本库提供。
它的 requirement 集合会随索引层的需要继续扩充，每次扩充对外部实现者都是破坏性的。
把它当成一个封闭协议来用 —— 消费它（写 `<MachO: ObjCMetadataSource>` 的泛型代码）没问题，
实现它请先开 issue。
