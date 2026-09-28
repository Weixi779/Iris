# Network 技术架构

Network 负责将 `URL` 转换为完整的 encoded byte response，不解释图片格式，也不拥有 Cache、Decode、Process 或 UI 语义。

相关文档：[总体架构](../../ARCHITECTURE.md) · [Pipeline 技术架构](Pipeline.md) · [Caching 技术架构](Caching.md) · [KeyedTaskCoalescer 实施方案](../Implementation/KeyedTaskCoalescer.md) · [Decoding 实施方案](../Implementation/Decoding.md)

## 结构

```text
Sources/Iris/Network/
├── Domain/
│   ├── ImageNetworkRequest.swift
│   ├── ImageNetworkRequestIdentity.swift
│   └── ImageNetworkResponse.swift
├── ImageNetworkProvider.swift
└── IrisProvider/
    ├── IrisNetworkProvider.swift
    ├── IrisSessionTransport.swift
    └── IrisResponseCollector.swift
```

## 公共模型

```swift
public protocol ImageNetworkProvider: Sendable {
    func request(for url: URL) async throws -> ImageNetworkRequest
}

public struct ImageNetworkRequest: Sendable {
    public let identity: ImageNetworkRequestIdentity

    public init(
        identity: ImageNetworkRequestIdentity,
        operation: @escaping @Sendable () async throws -> ImageNetworkResponse
    )
}

public struct ImageNetworkResponse: Sendable {
    public let data: Data
    public let urlResponse: URLResponse?
}
```

`ImageNetworkProvider` 是唯一公共替换边界，完整拥有请求准备、Identity、网络执行、响应验证与转换，以及 Task cancellation 到底层工作的桥接。

`request(for:)` 可以异步准备 Token、Header 和签名，但必须返回冷 Request，不得提前启动 Response 工作。Request operation 由 Pipeline 在 KeyedTaskCoalescer 内执行。

需要认证 GET、POST、自定义 Session/Delegate、Alamofire 或私有协议时，实现完整 Provider。Iris 不公开 RequestBuilder 或 Transport 协议。

## Request Identity

```swift
public struct ImageNetworkRequestIdentity: Hashable, Sendable {
    public init<Value: Hashable & Sendable>(_ value: Value)
    public static func unique() -> Self
}
```

两个 Identity 相等表示：在同一个 Pipeline-scoped KeyedTaskCoalescer 内，通过该 Provider 执行时可以安全共享同一份 Response。

- Provider 负责生成 Identity；
- Identity 的 equality 和 hash 在 Execution 生命周期内必须稳定；
- 默认 Provider 使用完整 URL，path、query 与 CDN 参数均参与相等性；
- 无法稳定快照账号、Header、Cookie 或认证状态时使用 `.unique()`；
- `.unique()` 仍进入 KeyedTaskCoalescer，但不会加入其他工作；
- Identity 只服务进程内网络工作，不是 Cache Key、资源 signature 或 Decode Identity。

## Iris 默认实现

`IrisNetworkProvider` 是固定 GET 的默认实现：

- 保留完整 URL 与 query；
- 不设置 body；
- 禁用 URL Cache、Cookie Storage、Credential Storage 和 additional headers；
- 接受 `200..<300`，保留原始 Data 与 URLResponse；
- 使用 `IrisSessionTransport` 执行 URLSession 请求。

```text
IrisNetworkProvider
└── IrisSessionTransport
    ├── owned URLSession
    └── IrisResponseCollector per task
        ├── task-specific URLSessionDataDelegate
        ├── bounded Data buffer
        └── one terminal continuation
```

Provider 和 Request operation 都会持有 transport。每个 URLSessionTask 独占一个 Collector，不存在 Session 级 Registry、共享锁或公共 shutdown API。

Swift Task cancellation 会取消对应 URLSessionTask，完成结果由该任务的 Collector 单点交付。

## 响应字节准入

默认 transport 在字节累计阶段实施单响应上限：

```text
min(200 MiB, physicalMemory / 10)
```

- `Content-Length` 仅用于提前拒绝；
- 实际累计量是最终裁决；
- 恰好达到上限允许完成，超出时取消任务且不返回部分 Data；
- 该限制不代表全 Pipeline 内存预算或并发背压。

自定义 Provider 负责在自己的字节物化边界实施资源准入。

## Pipeline 交接

Image Cache 与 Data Cache lookup 都发生在
`ImageNetworkProvider.request(for:)` 之前，因此 Provider 尚未准备
Token、Header、签名或其他认证上下文。Network Request Identity
不能反向保护任一 Cache Key：

- `ImageCache` 与 backing keyspace 构成 final-result compatibility domain。
  共享表示相同 Image Key 在 Provider、账号、资源以及解码/处理
  scope 下都对应可互换的最终图片。
- `ImageDataCache` 与 backing keyspace 构成 encoded-resource compatibility
  domain。共享表示相同 Data Key 在相关 Provider 与账号 scope 下都对应
  可互换的 encoded bytes。

两个 compatibility domain 独立判断、独立隔离：

- encoded bytes 不可互换时，只需为 Data Key 加入稳定 namespace，或使用
  不同 Data Store/keyspace；
- 最终图片不可互换时，只需为 Image Resource Key 加入稳定 namespace，
  或使用不同 Image Store/keyspace；
- 只有两个结果都不可互换时，才同时隔离两类 Key。

```text
URL
→ ImageNetworkProvider
→ ImageNetworkRequest
→ Image Coalescer operation
  → Network Coalescer
  → ImageNetworkResponse
  → EncodedImageData
→ Decoding
```

Pipeline 在最终不可变 bytes 形成后创建 `EncodedDataWorkIdentity`。它是一次进程内 snapshot 证明，不由 Provider 创建，也不能持久化为 Cache Key。

外层 Network-capable Image Work 的完整身份是：

```text
NetworkImageLoadWorkIdentity
= ImageNetworkRequestIdentity
+ ImageDataCacheAccessIdentity?
+ ImageCacheAccessIdentity?
+ pixelTarget
+ displayScale
```

Cache access 决定这次完整 Load 可以读取和回写的逻辑 keyspace；相同 Request Identity、pixel target 与 display scale，但 Cache access 不同的 Load 只能共享内层 Network Work，不能合并整条 Decode/回写链路。未配置对应 Cache 时省略该 access；两类 Cache 都未配置时才退化为 Request Identity + pixel target + display scale。内层 Network Work 始终只使用 Request Identity，因此不同 pixel target/scale 仍可共享相同 encoded response。

## 错误边界

`IrisNetworkProvider.Error` 只承载默认 Provider 主动产生的配置、响应缺失、字节超限和 HTTP status 错误。

URLSession、自定义 Client、认证、解密和转换错误保持原始类型。Consumer 主动取消由 run 边界归一为 `CancellationError`。

## 非目标

- 内置 POST、上传、文件下载或 RetryPolicy；
- 公共 RequestBuilder、Transport 或运行中控制句柄；
- HTTP Cache 作为图片缓存核心；
- `v0.1.0-beta.1` 不提供公共 progress、metrics、streaming 或 progressive response 模型；
- 自动分析或哈希任意 URLRequest；
- 全局 Session、Provider、Registry 或 KeyedTaskCoalescer；
- 跨响应总内存预算与背压。

只有真实消费者无法通过完整 Provider 与闭包型 Request 表达需求时，才重新打开公共边界。
