# Caching 技术架构

> 状态：Cache-first Pipeline 与 Cache target 边界已落地。本文记录存储合同、Identity 与运行语义；默认 Store 和具体淘汰算法另行实现。

相关文档：[总体架构](../../ARCHITECTURE.md) · [Pipeline 技术架构](Pipeline.md) · [Network 技术架构](Network.md) · [Decoding 实施方案](../Implementation/Decoding.md) · [Work Pool 实施方案](../Implementation/WorkPool.md)

## Target 与所有权

`Iris` 拥有 Pipeline 可直接消费的 `ImageCache` / `ImageDataCache` facade、package-only endpoint port/access identity，以及静态图片准入。`IrisCache` 单向依赖 `Iris`，拥有 `CacheKeyProviding`、`ImageStoring`、`ImageDataStoring`、`ImageCacheKey`、URL Key Provider 与 configured endpoint construction；默认 Memory/Disk Store、稳定物理 Key 和淘汰策略也归 `IrisCache`。

`IrisPresentation` 与 `IrisAnimation` 都不依赖 `IrisCache`。组合者用 `IrisCache` 的构造 API 得到 facade，把它们注入 `ImagePipeline`；`IrisPresentation` 只接收配置完成的 Pipeline，`IrisAnimation` 再通过 Presentation Renderer 边界可选接管动画播放。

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

一个 `ImageCache` endpoint 与其 backing Store 的逻辑 keyspace 共同构成 final-result compatibility domain。相同 Image Key 必须在 Decoder 链、解码配置、未来 Processor 语义以及 Provider / 账号 / 资源 scope 上都代表可互换的最终图片。Image Cache 查询发生在 Provider 准备 Token、Header、签名或其他认证上下文之前，因此 Network Request Identity 不能保护错误的图片 keyspace。若同一 URL 在不同 scope 下可能产生不同最终图片，必须使用带稳定 scope namespace 的 Resource Key 或独立物理 Store/keyspace。把同一 endpoint 交给多个 Pipeline，就是组合者对上述兼容性的追认；仅创建不同 endpoint 只隔离进程内 Work Identity，不能隔离共享 Store 中的相同物理 Key。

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
        CachedPool["Cached Image Load Pool"]
        NetworkLoadPool["Network-capable Image Load Pool"]
        NetworkPool["Network Pool"]
        DecodePool["Decode Pool"]
        Orchestration --> CachedPool
        Orchestration --> NetworkLoadPool
        NetworkLoadPool --> NetworkPool
        CachedPool --> DecodePool
        NetworkLoadPool --> DecodePool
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
    CachedPool --> DataEndpoint
    NetworkLoadPool --> DataEndpoint
```

Pipeline 强持有可选 Cache facade，但不拥有它们的全局生命周期，也不清空、shutdown 或热改外部 Store。文件、SQLite、远端、多级查询、promotion 和 write fan-out 都可以由一个组合 Store 自行完成；Pipeline 只看见一个 Image facade 和一个 Data facade，不依赖 `IrisCache` 的 Key/Store 类型。

## Key 与 Identity

`CacheKeyProviding<Input, Key>` 同步产生资源 Key。每个公开 Load 先生成至多一次 Image Cache access snapshot 并完成 fast lookup；只有 miss 且配置了 Data Cache 时，才生成一次 Data Cache access snapshot。两类 snapshot 各自贯穿后续重查、读写与外层 Work Identity。

```text
ImageCacheKey<ResourceKey>
= ResourceKey
+ pixelTarget
+ displayScale
+ future ordered Processor identities
```

- Memory-only 组合中的 Resource Key 只需在 configured cache 生命周期内保持稳定的值语义。
- 与持久 Store 组合时，Key Provider 必须让同一领域输入跨进程产生相同的 Resource Key 值；进程 UUID、`ObjectIdentifier`、临时 Work Identity 等进程内身份不满足这项合同。
- 持久 Store 负责把完整 Key 稳定编码为 backend 的物理位置，不得持久化 `hashValue`。默认文件实现可以对稳定编码后的 bytes 使用 SHA-256 生成文件名，但 SHA-256 不是资源身份本身。
- 默认 Key Provider 使用完整最终 URL，保留 path、query 与 CDN 尺寸参数。
- Image Cache 总由 Iris 追加已规范化的 pixel target 与 display scale；Data Cache Key 不包含这些输出语义。
- Cache access identity 保留 endpoint scope、具体 Key 类型和值相等性，但不持久，也不充当物理 Key。
- Image Cache Key 只在所属 final-result compatibility domain 内有意义；它不单独证明两个 Pipeline 的 Decoder、Processor 或 Provider / 账号 / 资源 scope 兼容。
- Data Cache Key 只在所属 encoded-resource compatibility domain 内有意义；它不会自动包含 Provider 的账号、认证或 Header scope。

Pipeline 使用四个独立 Work Identity：

```text
Cached Image Load
└── CachedImageLoadWorkIdentity
    = ImageDataCacheAccessIdentity
    + ImageCacheAccessIdentity?
    + pixelTarget
    + displayScale

Network-capable Image Load
└── NetworkImageLoadWorkIdentity
    = ImageNetworkRequestIdentity
    + ImageDataCacheAccessIdentity?
    + ImageCacheAccessIdentity?
    + pixelTarget
    + displayScale

Network
└── ImageNetworkRequestIdentity

Decode
└── EncodedDataWorkIdentity + pixelTarget + displayScale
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
    DataAccess --> CachedPool["Cached Image Load Pool"]
    CachedPool --> Recheck{"Image Cache recheck hit?"}
    Recheck -- "yes" --> Poster
    Recheck -- "no" --> Read["await Data Store lookup"]
    Read --> DataResult{"Data result"}
    DataResult -- "Data" --> Snapshot["Create snapshot token"] --> Decode["Decode Pool"]
    DataResult -- "nil" --> Prepare["Per-Consumer Provider preparation"]
    HasData -- "no" --> Prepare

    Prepare --> NetworkLoad["Network-capable Image Load Pool"]
    NetworkLoad --> Race{"Image Cache recheck hit?"}
    Race -- "yes" --> Poster
    Race -- "no" --> Network["Network Pool"] --> NetworkSnapshot["Data + snapshot token"] --> Decode

    Decode --> Origin{"Source origin"}
    Origin -- "Data Cache" --> Admission{"animation"}
    Origin -- "Network" --> StoreData["await Data Cache insert<br/>if configured"] --> Admission
    Admission -- "poster" --> StoreImage["Image Cache insert"] --> Return
    Admission -- "animated" --> Return
```

没有 Data Cache 时不创建 Cached Image Load；没有 Image Cache 时不执行空重查；两者都未配置时，Network-capable Identity 退化为 Network Request Identity + pixel target + display scale。不建立独立 Data Read WorkPool：不同输出变体的 Cache-only Load 可以各自读取 Data，需要 single-flight 的 Store 可在自己的 I/O 边界内实现。

## 错误与取消

| 位置 | Pipeline 语义 |
|---|---|
| Image Store `nil` | miss，继续 Data Store |
| Image Store admission rejection | 正常结果 |
| Data Store `nil` | miss，继续 Provider/Network |
| Data Store lookup `throw` | 报告原始错误，继续 Provider/Network |
| cached Data decode failure | 原样失败，不删除、不隐式回源 |
| Network/decode failure | 不写任何 Cache |
| Data Store insert `throw` | 报告原始错误，继续 Image Cache 准入并交付成功结果 |
| Data Store `CancellationError` | 保持取消，不回源、不报告缓存故障 |

Data Store insert 是 `image(for:)` 的明确挂起点，不使用 fire-and-forget。Network Data 只在 Decode 成功后写入，避免持久化无法被当前 Decoder 链消费的 bytes。

Pipeline 的 `onDataCacheFailure` 接收失败操作（read/write）、发起共享操作的请求 URL 和 Store 原始错误。不传回调时写入系统日志；传入时由工程负责记录。回调在实际执行读写的共享 Work 内同步调用，每次失败操作报告一次，不按 Consumer 重复报告；不同变体若实际执行了多次读写，则分别报告。回调可能并发执行，应快速返回，不保证主线程。

降级只适用于 Pipeline 加载中的 Data Store 读写。直接调用 `ImageDataCache` 的 value、insert、removeValue、removeAll 仍然抛错；Store 自己也保留真实完成点和错误合同。一次故障不会让 Pipeline 永久禁用 Store。若普通 I/O 错误与任务取消同时发生，先报告实际错误，再通过 cancellation check 停止后续阶段；`CancellationError` 本身不作为缓存故障报告。

Consumer 通过外层 Load Subscription 独立取消。最后一个 Consumer 离开时，取消信号传给当前 Data Store、Network 或 Decode Subscription；只有对应内层 Work 也没有其他 Consumer 时，底层 Task 才取消。Store 忽略取消并返回后，阶段间的 cancellation check 会阻止新 token、Decode 或后续写入。已完成的物理写入不回滚。

## 动画准入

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
- 独立 Data Read/Write WorkPool、Cache Stage 或带 `level` 的 Store 数组；
- best-effort/write-behind、stale refresh、corrupt-entry 自动修复或隐式回源；
- compatible-size hit、跨 Pipeline Cache I/O 合并或 Processor 的最终缓存语义；
- `v0.1.0-beta.1` 不提供公共 Profiler/Event 模型与指标持久化。

只有真实实现无法用 `CacheKeyProviding + Store` 表达，才重新讨论高层 Cache protocol；默认 Memory/Disk Store 直接在 `IrisCache` 中实现。只有 Profiler 或大型动画 Data benchmark 证明重复 I/O/分配已成为明确问题，才重新讨论独立 Data Read WorkPool。
