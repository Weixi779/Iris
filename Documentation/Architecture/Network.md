# Network 技术架构

Network 负责将 `URL` 转换为完整的 encoded byte response，不解释图片格式，也不拥有 Cache、Decode、Process 或 UI 语义。

相关文档：[总体架构](../../ARCHITECTURE.md) · [Pipeline 技术架构](Pipeline.md) · [Caching 技术架构](Caching.md) · [KeyedTaskCoalescer 实施方案](../Implementation/KeyedTaskCoalescer.md) · [Decoding 实施方案](../Implementation/Decoding.md)

## 结构

```text
Sources/Iris/Network/
├── Domain/
│   ├── NetworkError.swift
│   ├── NetworkRequest.swift
│   ├── NetworkRequest+Identity.swift
│   └── NetworkResponse.swift
├── NetworkClient.swift
└── URLSession/
    ├── URLSessionClient.swift
    └── ResponseCollector.swift
```

## 公共模型

```swift
public protocol NetworkClient: Sendable {
    func request(for url: URL) async throws -> NetworkRequest
}

public struct NetworkRequest: Sendable {
    public let identity: NetworkRequest.Identity

    public init(
        identity: NetworkRequest.Identity,
        operation: @escaping @Sendable () async throws -> NetworkResponse
    )
}

public struct NetworkResponse: Sendable {
    public let data: Data
    public let urlResponse: URLResponse?
}
```

`NetworkClient` 是唯一公共替换边界，完整拥有请求准备、Identity、网络执行、响应验证与转换，以及 Task cancellation 到底层工作的桥接。

`request(for:)` 可以异步准备 Token、Header 和签名，但必须返回冷 Request，不得提前启动 Response 工作。Request operation 由 Pipeline 在 KeyedTaskCoalescer 内执行。

需要认证 GET、POST、自定义 Session/Delegate、Alamofire 或私有协议时，实现完整 Client。Iris 不公开 RequestBuilder 或 Transport 协议。

## Request Identity

```swift
extension NetworkRequest {
    public struct Identity: Hashable, Sendable {
        public init<Value: Hashable & Sendable>(_ value: Value)
        public static func unique() -> Self
    }
}
```

两个 Identity 相等表示：在同一个 Pipeline-scoped KeyedTaskCoalescer 内，通过该 Client 执行时可以安全共享同一份 Response。

- Client 负责生成 Identity；
- Identity 的 equality 和 hash 在 Execution 生命周期内必须稳定；
- 默认 Client 使用完整 URL，path、query 与 CDN 参数均参与相等性；
- 无法稳定快照账号、Header、Cookie 或认证状态时使用 `.unique()`；
- `.unique()` 仍进入 KeyedTaskCoalescer，但不会加入其他工作；
- Identity 只服务进程内网络工作，不是 Cache Key、资源 signature 或 Decode Identity。

## Iris 默认实现

`URLSessionClient` 是固定 GET 的默认实现：

- 保留完整 URL 与 query；
- 不设置 body；
- 禁用 URL Cache、Cookie Storage、Credential Storage 和 additional headers；
- 接受 `200..<300`，保留原始 Data 与 URLResponse；
- 直接拥有 URLSession，负责启动请求、取消桥接和 `async throws` 返回。

```text
URLSessionClient
├── owned URLSession
├── async continuation + cancellation bridge
└── ResponseCollector per task
    ├── task-specific URLSessionDataDelegate
    ├── bounded Data buffer
    └── one completion closure
```

Client 持有 Session，Request operation 捕获 Client，因此原始 Client 离开作用域后，已准备的 Request 仍能完成。每个 URLSessionTask 在完成前强持有自己的 Collector，不存在 Session 级 Registry 或公共 shutdown API。Client 的每次执行用独立取消桥接记录提前到达的取消，在 completion 与 delegate 就绪后才交接底层任务；锁只保护这次交接，不参与 Data 收集。

Collector 接收 response 和 chunk、检查大小，并在完成时通过注入的闭包交付一次 `Result<NetworkResponse, any Error>`。它不持有 continuation，也不负责启动或桥接调用方取消。Client 将该结果恢复为 `async throws`；这里的 Result 仅用于内部 delegate 到异步调用的交接。

Swift Task cancellation 会取消对应 URLSessionTask。Collector 主动拒绝响应时保留具体大小错误，避免被随后的底层取消错误覆盖；调用方自身取消时由 Client 归一为 `CancellationError`。HTTP status 在完整响应形成后验证。

## 响应字节准入

默认 Client 配置单响应上限，由 Collector 在字节累计处执行检查：

```text
min(200 MiB, physicalMemory / 10)
```

- `Content-Length` 仅用于提前拒绝；
- 实际累计量是最终裁决；
- 恰好达到上限允许完成，超出时取消任务且不返回部分 Data；
- 该限制不代表全 Pipeline 内存预算或并发背压。

自定义 Client 负责在自己的字节物化边界实施资源准入。

## Pipeline 交接

Image Cache 与 Data Cache lookup 都发生在
`NetworkClient.request(for:)` 之前，因此 Client 尚未准备
Token、Header、签名或其他认证上下文。Network Request Identity
不能反向保护任一 Cache Key：

- `ImageCache` 与 backing keyspace 构成 final-result compatibility domain。
  共享表示相同 Image Key 在 Client、账号、资源以及解码/处理
  scope 下都对应可互换的最终图片。
- `ImageDataCache` 与 backing keyspace 构成 encoded-resource compatibility
  domain。共享表示相同 Data Key 在相关 Client 与账号 scope 下都对应
  可互换的 encoded bytes。

两个 compatibility domain 独立判断、独立隔离：

- encoded bytes 不可互换时，只需为 Data Key 加入稳定 namespace，或使用
  不同 Data Store/keyspace；
- 最终图片不可互换时，只需为 Image Resource Key 加入稳定 namespace，
  或使用不同 Image Store/keyspace；
- 只有两个结果都不可互换时，才同时隔离两类 Key。

```text
URL
→ NetworkClient
→ NetworkRequest
→ Image Coalescer operation
  → Network Coalescer
  → NetworkResponse
  → EncodedImageData
→ Decoding
```

Pipeline 在最终不可变 bytes 形成后创建 `EncodedDataWorkIdentity`。它是一次进程内 snapshot 证明，不由 Client 创建，也不能持久化为 Cache Key。

外层 Network-capable Image Work 的完整身份是：

```text
NetworkImageLoadWorkIdentity
= NetworkRequest.Identity
+ ImageDataCacheAccessIdentity?
+ ImageCacheAccessIdentity?
+ pixelTarget
+ displayScale
```

Cache access 决定这次完整 Load 可以读取和回写的逻辑 keyspace；相同 Request Identity、pixel target 与 display scale，但 Cache access 不同的 Load 只能共享内层 Network Work，不能合并整条 Decode/回写链路。未配置对应 Cache 时省略该 access；两类 Cache 都未配置时才退化为 Request Identity + pixel target + display scale。内层 Network Work 始终只使用 Request Identity，因此不同 pixel target/scale 仍可共享相同 encoded response。

## 错误边界

`NetworkError` 只承载默认 Client 主动产生的配置、响应缺失、字节超限和 HTTP status 错误。

URLSession、自定义 Client、认证、解密和转换错误保持原始类型。默认 Client 桥接调用方取消；Pipeline 的 coalescer 同样将单个 Consumer 的主动取消归一为 `CancellationError`。

## 非目标

- 内置 POST、上传、文件下载或 RetryPolicy；
- 公共 RequestBuilder、Transport 或运行中控制句柄；
- HTTP Cache 作为图片缓存核心；
- 当前只交付完整 Data，不提供公共 progress、metrics、streaming 或 progressive response 模型；
- 自动分析或哈希任意 URLRequest；
- 全局 Session、Client、Registry 或 KeyedTaskCoalescer；
- 跨响应总内存预算与背压。

只有真实消费者无法通过完整 Client 与闭包型 Request 表达需求时，才重新打开公共边界。
