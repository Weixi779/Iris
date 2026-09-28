# Caching 技术架构

> 状态：Cache-first Pipeline、读写失败降级与默认 LRU 缓存组合已落地。本文记录存储合同、Identity、默认配置与运行语义。

相关文档：[总体架构](../../ARCHITECTURE.md) · [Pipeline 技术架构](Pipeline.md) · [Network 技术架构](Network.md) · [Decoding 实施方案](../Implementation/Decoding.md) · [KeyedTaskCoalescer 实施方案](../Implementation/KeyedTaskCoalescer.md)

## Target 与所有权

`Iris` 拥有 Pipeline 可直接消费的 `ImageCache` / `ImageDataCache` facade、package-only endpoint port/access identity，以及静态图片准入。`IrisCache` 单向依赖 `Iris`，拥有 `CacheKeyProviding`、`ImageStoring`、`ImageDataStoring`、`ImageCacheKey`、URL Key Provider 与 configured endpoint construction；默认 Memory/Disk Store、稳定物理 Key 和淘汰策略也归 `IrisCache`。

`IrisPresentation` 与 `IrisAnimation` 都不依赖 `IrisCache`。组合者用 `IrisCache` 的构造 API 得到 facade，把它们注入 `ImagePipeline`；`IrisPresentation` 只接收配置完成的 Pipeline，`IrisAnimation` 再通过 Presentation Renderer 边界可选接管动画播放。

## 默认缓存组合

`DefaultImageCaches` 位于 `IrisCache`，持有同步 `imageCache` 和可选的异步 `dataCache`，并提供 `diskUsage` 与 `removeAll()`。内存 LRU、磁盘索引、文件系统边界与恢复由 Iris 自己实现，不引入外部包依赖。Latte 仅作为设计参考。

- 内存默认预算 64 MiB，按插入时记录的 bitmap 字节计算，命中更新 LRU；零预算不准入图片。无法确定 raster 成本的图片不准入。该预算不代表进程总内存，也不计对象开销。
- 磁盘由调用方显式提供独占目录，默认软预算 256 MiB；占用超过 95% 时按 LRU 清理到 90%。按临时文件的实际分配成本检查准入，超大候选不会替换旧值；临时分配和失败后的残留占用可能超过预算。
- TTL 从最近一次成功写入计时，TTI 从最近一次成功读写计时，二者均可选，默认关闭。配置跟随实例；启动、读取和写入时按需清理，不添加定时器或应用生命周期监听。
- Data Key 是完整 URL 的 UTF-8，以 SHA-256 派生文件名；Image Key 继续追加 pixel target、display scale 与有序 Processor identifiers。不兼容的账号、Provider 或解码配置由不同缓存实例和目录隔离。
- 构造函数等待磁盘启动恢复完成；失败时调用 `onDiskInitializationFailure` 或写系统日志，然后提供只有内存的组合。任务取消仍抛出，不伪装成初始化成功。
- `diskUsage` 等待此前 Store 操作，返回磁盘索引记录的 resident 文件分配空间；不含 marker、目录和临时文件，没有初始化成功的磁盘 Store 时返回 `nil`。它是最近观测值，不是实时目录扫描；恢复失败时保留最后一份观测。
- `removeAll()` 先清内存，再等待磁盘清理；失败向调用者抛出，已完成的清理不回滚，也不取消在途加载。直接访问两个 facade 的管理 API 同样保留原始错误。

缓存目录由一个实例在一个进程内独占。目录标记证明文件归属，不是跨实例或跨进程的运行锁；不要把同一路径交给两个正在使用的组合，也不要与业务持久资源混用。

文件操作与索引更新在同一条串行队列上完整执行。写入先完成临时文件与时间元数据，再替换目标；启动恢复会清理可识别的暂存文件，并从文件元数据恢复占用、过期时间和 LRU 次序。目录包含未知文件或符号链接时，初始化和批量清理拒绝继续；不会把整个目录递归删除。原子替换不承诺断电后的持久性。

写入或批量清理失败后，Store 先重建索引再返回错误；重建也失败时拒绝后续读写，直到显式清理成功或重建实例。已完成的文件变化不回滚，失败后可能暂时超预算。读取更新访问时间失败也会向上传递错误。取消在入队前检查；已入队操作会完成文件操作和必要恢复后才返回，不在 I/O 中途释放串行所有权。

## 存储与 Cache endpoint

`IrisCache` 按 Pipeline 中的 Value 语义区分两类 Store，不按物理介质区分：

| 边界 | Value | 调用模型 |
|---|---|---|
| `ImageStoring<Key>` | 最终静态 `PlatformImage` | 同步、快速、不抛错 |
| `ImageDataStoring<Key>` | encoded `Data` | `async throws` |

```swift
public protocol ImageStoring<Key>: Sendable {
    associatedtype Key: Hashable & Sendable

    func value(for key: Key) -> PlatformImage?
    func insert(_ image: PlatformImage, for key: Key)
    func removeValue(for key: Key)
    func removeAll()
}

public protocol ImageDataStoring<Key>: Sendable {
    associatedtype Key: Hashable & Sendable

    func value(for key: Key) async throws -> Data?
    func insert(_ data: Data, for key: Key) async throws
    func removeValue(for key: Key) async throws
    func removeAll() async throws
}
```

Store 是已知完整 Key 后的 keyed mechanism：它拥有状态、并发安全、准入、淘汰、过期、容量与 I/O，但不认识 `ImageRequest`、pixel target 或 display scale；未来若引入细粒度缓存观测，也应位于 Store 边界。`nil` 只表示 miss；`insert` 正常返回不保证候选一定被准入或继续驻留。`ImageStoring` 只能接收和返回确定的静态图片。

`ImageCache` 与 `ImageDataCache` 是 `Iris` 暴露的、request-facing `final class` facade。`IrisCache` 的构造 API 把 Key Provider、Store 与 Iris 的 package-only endpoint/access 规则绑定为一个 scope；配置完成的 facade 可以被 Pipeline 和调用方同时持有并独立读写。首版不再增加可替换整套 facade 语义的高层 Cache protocol；变化边界保留在 Key Provider 与 Store。

一个 `ImageCache` endpoint 与其 backing Store 的逻辑 keyspace 共同构成 final-result compatibility domain。相同 Image Key 必须在 Decoder 链、解码配置、有序 Processor 语义以及 Provider / 账号 / 资源 scope 上都代表可互换的最终图片。Image Cache 查询发生在 Provider 准备 Token、Header、签名或其他认证上下文之前，因此 Network Request Identity 不能保护错误的图片 keyspace。若同一 URL 在不同 scope 下可能产生不同最终图片，必须使用带稳定 scope namespace 的 Resource Key 或独立物理 Store/keyspace。把同一 endpoint 交给多个 Pipeline，就是组合者对上述兼容性的追认；仅创建不同 endpoint 只隔离进程内 Work Identity，不能隔离共享 Store 中的相同物理 Key。

一个 `ImageDataCache` endpoint 与其 backing Store 的逻辑 keyspace 共同构成 encoded-resource compatibility domain。Data Cache 查询发生在 Provider 准备 Token、Header、签名或其他认证上下文之前；共享 endpoint 或物理 keyspace 表示相同 Data Key 对相关 Provider 与账号 scope 都对应可互换的 encoded bytes。若同一 URL 在不同 scope 下可能返回不同 bytes，必须使用稳定 namespaced Data Key 或不同 Store；创建不同 endpoint 只隔离 Work Identity，不能隔离相同物理 Key。

Resource Key namespace 只隔离 `value`、`insert` 与 `removeValue` 等 keyed operation。`ImageCache` 与 `ImageDataCache` 的 `removeAll` 都直接清空 configured Store 拥有的全部值；共享同一 Store 即共享 bulk-clear domain，不能依靠 Resource Key 获得独立清理。需要独立清空时应配置不同 Store，或让具体 Store 自己拥有 namespace/物理目录并定义对应的 `removeAll` 范围。首版不提供通用 namespace wrapper。

```text
ImageCache
= CacheKeyProviding<URL, ResourceKey>
+ ImageStoring<ImageCacheKey<ResourceKey>>

ImageDataCache
= CacheKeyProviding<URL, DataKey>
+ ImageDataStoring<DataKey>
```

## 所有权

```mermaid
flowchart LR
    Caller["Caller"] --> Pipeline

    subgraph Pipeline["ImagePipeline"]
        Orchestration["Cache-first orchestration"]
        CachedCoalescer["Cached Image Load Coalescer"]
        NetworkLoadCoalescer["Network-capable Image Load Coalescer"]
        NetworkCoalescer["Network Coalescer"]
        DecodeCoalescer["Decode Coalescer"]
        Orchestration --> CachedCoalescer
        Orchestration --> NetworkLoadCoalescer
        NetworkLoadCoalescer --> NetworkCoalescer
        CachedCoalescer --> DecodeCoalescer
        NetworkLoadCoalescer --> DecodeCoalescer
    end

    subgraph ImageEndpoint["ImageCache endpoint"]
        ImageKey["Key Provider + Pixel Target + Display Scale"]
        ImageStore["ImageStoring<br/>PlatformImage"]
        ImageKey --> ImageStore
    end

    subgraph DataEndpoint["ImageDataCache endpoint"]
        DataKey["Key Provider"]
        DataStore["ImageDataStoring<br/>Data"]
        DataKey --> DataStore
    end

    Orchestration --> ImageEndpoint
    CachedCoalescer --> DataEndpoint
    NetworkLoadCoalescer --> DataEndpoint
```

Pipeline 强持有可选 Cache facade，但不拥有它们的全局生命周期，也不清空、shutdown 或热改外部 Store。文件、SQLite、远端、多级查询、promotion 和 write fan-out 都可以由一个组合 Store 自行完成；Pipeline 只看见一个 Image facade 和一个 Data facade，不依赖 `IrisCache` 的 Key/Store 类型。

## Key 与 Identity

`CacheKeyProviding<Input, Key>` 同步产生资源 Key。每个公开 Load 先生成至多一次 Image Cache access snapshot 并完成 fast lookup；只有 miss 且配置了 Data Cache 时，才生成一次 Data Cache access snapshot。两类 snapshot 各自贯穿后续重查、读写与外层 Work Identity。

```text
ImageCacheKey<ResourceKey>
= ResourceKey
+ pixelTarget
+ displayScale
+ ordered Processor identifiers
```

- Memory-only 组合中的 Resource Key 只需在 configured cache 生命周期内保持稳定的值语义。
- 与持久 Store 组合时，Key Provider 必须让同一领域输入跨进程产生相同的 Resource Key 值；进程 UUID、`ObjectIdentifier`、临时 Work Identity 等进程内身份不满足这项合同。
- 持久 Store 负责把完整 Key 稳定编码为 backend 的物理位置，不得持久化 `hashValue`。默认文件实现可以对稳定编码后的 bytes 使用 SHA-256 生成文件名，但 SHA-256 不是资源身份本身。
- 默认 Key Provider 使用完整最终 URL，保留 path、query 与 CDN 尺寸参数。
- Image Cache 总由 Iris 追加已规范化的 pixel target、display scale 与有序 Processor identifier 数组；Data Cache Key 不包含这些输出语义。
- Cache access identity 保留 endpoint scope、具体 Key 类型和值相等性，但不持久，也不充当物理 Key。
- Image Cache Key 只在所属 final-result compatibility domain 内有意义；它不单独证明两个 Pipeline 的 Decoder、Processor 或 Provider / 账号 / 资源 scope 兼容。
- Data Cache Key 只在所属 encoded-resource compatibility domain 内有意义；它不会自动包含 Provider 的账号、认证或 Header scope。

Pipeline 使用五个独立 Work Identity：

```text
Cached Image Load
└── CachedImageLoadWorkIdentity
    = ImageDataCacheAccessIdentity
    + ImageCacheAccessIdentity?
    + pixelTarget
    + displayScale
    + ordered Processor identifiers

Network-capable Image Load
└── NetworkImageLoadWorkIdentity
    = ImageNetworkRequestIdentity
    + ImageDataCacheAccessIdentity?
    + ImageCacheAccessIdentity?
    + pixelTarget
    + displayScale
    + ordered Processor identifiers

Network
└── ImageNetworkRequestIdentity

Decode
└── EncodedDataWorkIdentity + pixelTarget + displayScale

Process
└── DecodeWorkIdentity + ordered Processor identifiers
```

Cache Key/access identity 不能单独授权 Network 或 Decode 合并。Network 只信任 Provider 给出的 Request Identity；Decode 只信任某次不可变 Data snapshot 创建的 `EncodedDataWorkIdentity`。Data Store 的每次独立命中都生成新 snapshot token，相同 Cache-only Work 的 Consumer 才共享该 token。

## 运行流程

```mermaid
flowchart TD
    Start["image(for: ImageRequest)"] --> ImageAccess["Resolve Image Cache access if configured"]
    ImageAccess --> Fast{"Image Cache fast hit?"}
    Fast -- "yes" --> Poster["Rebuild .poster container"] --> Return["Return"]
    Fast -- "no" --> HasData{"Data Cache configured?"}

    HasData -- "yes" --> DataAccess["Resolve Data Cache access once"]
    DataAccess --> CachedCoalescer["Cached Image Load Coalescer"]
    CachedCoalescer --> Recheck{"Image Cache recheck hit?"}
    Recheck -- "yes" --> Poster
    Recheck -- "no" --> Read["await Data Store lookup"]
    Read --> DataResult{"Data result"}
    DataResult -- "Data" --> Snapshot["Create snapshot token"] --> Decode["Decode Coalescer"]
    DataResult -- "nil" --> Prepare["Per-Consumer Provider preparation"]
    HasData -- "no" --> Prepare

    Prepare --> NetworkLoad["Network-capable Image Load Coalescer"]
    NetworkLoad --> Race{"Image Cache recheck hit?"}
    Race -- "yes" --> Poster
    Race -- "no" --> Network["Network Coalescer"] --> NetworkSnapshot["Data + snapshot token"] --> Decode

    Decode --> Origin{"Source origin"}
    Origin -- "Data Cache" --> Process["Process if requested"]
    Origin -- "Network" --> StoreData["await Data Cache insert<br/>if configured"] --> Process
    Process --> Admission{"animation"}
    Admission -- "poster" --> StoreImage["Image Cache insert"] --> Return
    Admission -- "animated" --> Return
```

没有 Data Cache 时不创建 Cached Image Load；没有 Image Cache 时不执行空重查；两者都未配置时，Network-capable Identity 退化为 Network Request Identity + pixel target + display scale + Processor identifiers。不建立独立 Data Read Coalescer：不同输出变体的 Cache-only Load 可以各自读取 Data，需要 single-flight 的 Store 可在自己的 I/O 边界内实现。

## 错误与取消

| 位置 | Pipeline 语义 |
|---|---|
| Image Store `nil` | miss，继续 Data Store |
| Image Store admission rejection | 正常结果 |
| Data Store `nil` | miss，继续 Provider/Network |
| Data Store lookup `throw` | 报告原始错误，继续 Provider/Network |
| cached Data decode failure | 原样失败，不删除、不隐式回源 |
| Network/decode failure | 不写任何 Cache |
| Data Store insert `throw` | 报告原始错误，继续加工，成功后准入 Image Cache 并交付 |
| Processor failure | 保留已写入的 encoded Data，不准入 Image Cache，返回加工错误 |
| Data Store `CancellationError` | 保持取消，不回源、不报告缓存故障 |

Data Store insert 是 `image(for:)` 的明确挂起点，不使用 fire-and-forget。Network Data 在 Decode 成功后、Process 之前写入，避免持久化无法被当前 Decoder 链消费的 bytes，同时保留加工失败后的原图复用能力。

Pipeline 的 `onDataCacheFailure` 接收失败操作（read/write）、发起共享操作的请求 URL 和 Store 原始错误。不传回调时写入系统日志；传入时由工程负责记录。回调在实际执行读写的共享 Work 内同步调用，每次失败操作报告一次，不按 Consumer 重复报告；不同变体若实际执行了多次读写，则分别报告。回调可能并发执行，应快速返回，不保证主线程。

降级只适用于 Pipeline 加载中的 Data Store 读写。直接调用 `ImageDataCache` 的 value、insert、removeValue、removeAll 仍然抛错；Store 自己也保留真实完成点和错误合同。一次故障不会让 Pipeline 永久禁用 Store。若普通 I/O 错误与任务取消同时发生，先报告实际错误，再通过 cancellation check 停止后续阶段；`CancellationError` 本身不作为缓存故障报告。

Consumer 可以独立取消自己对外层 Load 的等待。最后一个 Consumer 离开时，取消信号传给当前 Data Store、Network、Decode 或 Process 等待；只有对应内层 Work 也没有其他 Consumer 时，底层 Task 才取消。Store 忽略取消并返回后，阶段间的 cancellation check 会阻止新 token、Decode、Process 或后续写入。已完成的物理写入不回滚。

## 动画准入

以下为无加工链的默认路径；非空加工链明确拒绝动画，不生成静态加工结果。

```text
.poster
→ ImageDataCache: allowed
→ ImageCache: insert PlatformImage

.animated
→ ImageDataCache: allowed
→ ImageCache: always skip
```

Image Cache 命中只能重建 `.poster`。动态结果即使有可立即展示的 `container.image`，也不能把它单独写成静态终态；后续 Data Cache 命中必须重新 Decode，恢复 poster 与 animation source。

静态准入在 endpoint 与 Store 两侧共同成立：`ImageCache` 忽略系统平台能够识别的动态图写入，并把这类动态读取视为 miss；`ImageStoring` conformer 仍必须保证不会保留或返回 Iris 无法通用探测的自定义动画子类或 opaque representation。

## 非目标

- 在 `Iris` Core target 内建 LRU、SIEVE、S3-FIFO、File/SQLite Store 或多层 Store；这些默认实现与策略属于 `IrisCache`；
- `Iris` 强制依赖 Latte；
- 高层 `ImageCache` protocol 或可热改 Cache Config；
- 独立 Data Read/Write Coalescer、Cache Stage 或带 `level` 的 Store 数组；
- best-effort/write-behind、stale refresh、corrupt-entry 自动修复或隐式回源；
- compatible-size hit、跨 Pipeline Cache I/O 合并、加工中间结果缓存或公共前缀共享；
- `v0.1.0-beta.1` 不提供公共 Profiler/Event 模型与指标持久化。

只有真实实现无法用 `CacheKeyProviding + Store` 表达，才重新讨论高层 Cache protocol；默认 Memory/Disk Store 直接在 `IrisCache` 中实现。只有 Profiler 或大型动画 Data benchmark 证明重复 I/O/分配已成为明确问题，才重新讨论独立 Data Read Coalescer。
