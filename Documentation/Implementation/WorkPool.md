# Work Pool 实施方案

> 状态：基础实现已完成并通过测试。本文既记录已经落地的首版合同，也保留后续 Review 不得悄悄改变的所有权和行为边界。

相关文档：[当前架构方向](../../ARCHITECTURE.md) · [Pipeline 技术架构](../Architecture/Pipeline.md) · [Network 技术架构](../Architecture/Network.md) · [Caching 技术架构](../Architecture/Caching.md) · [Decoding 实施方案](Decoding.md)

## 目标与边界

Work Pool 是 Iris 内部的共享工作协调器。它只回答四个问题：

1. 相同 Key 的工作是否已经执行；
2. 多个 Consumer 如何等待同一份终值；
3. 单个 Consumer 如何独立取消；
4. 工作完成、最后一个 Consumer 离开和同 Key 新工作并发时，状态如何保持正确。

当前实现一个泛型 Actor，并由 Pipeline 持有五个类型化实例：

```text
Cached Image Load
└── WorkPool<CachedImageLoadWorkIdentity, CacheLookup<ImageContainer>>

Network-capable Image Load
└── WorkPool<NetworkImageLoadWorkIdentity, ImageContainer>

Network
└── WorkPool<ImageNetworkRequestIdentity, EncodedImageData>

Decoding
└── WorkPool<DecodeWorkIdentity, ImageContainer>

Processing
└── WorkPool<ProcessWorkIdentity, ImageContainer>
```

五个实例共享实现，但不共享状态、Key、Output 或领域规则。Work Pool 位于无 UI 的 `Iris` target，保持 internal，不建立独立 target；`IrisCache`、`IrisPresentation` 与 `IrisAnimation` 都不能直接操作 Pool。

## 明确不负责

- 不解释 URL、Request、Data、Decoder 或图片格式；
- 不生成或修正领域 Identity；
- 不理解 Cache lookup、miss 或回写策略；
- 不提供全局 Registry；
- 不成为公开的 `TaskExecutor`、`ActorExecutor` 或 `SerialExecutor`；
- 不承载 Progress、渐进式 Preview 或任意多值事件；
- 不实现公平队列、并发度限制或背压；
- 不调用 Consumer 提供的任意 callback；
- 不保证不同 Work Pool 实例之间合并工作。

## 概念接口

首版接口保持 internal。以下签名用于固定职责，不是最终源码：

```swift
actor WorkPool<Key: Hashable & Sendable, Output: Sendable> {
    func subscribe(
        to key: Key,
        priority: TaskPriority?,
        operation: @escaping @Sendable () async throws -> Output
    ) -> WorkSubscription<Output>
}

struct WorkSubscription<Output: Sendable>: ~Copyable, Sendable {
    consuming func value() async throws -> Output
    consuming func cancel() async
}
```

约束如下：

- `Key` 必须在进入 Pool 前完成构造；Pool 不接受 `Key?`，也不决定“无 Key 是否合并”。
- `Key` 的 equality 与 hash 必须从 subscribe 开始到对应 Entry 完全移除始终稳定。`Hashable & Sendable` 本身不保证这一点；上层必须传入不可变 snapshot，不能擦除一个会原地改变哈希字段的引用对象。
- Network Identity 不可空；不能共享的网络请求使用 `.unique()`，仍由 Pool 统一管理 Entry 生命周期、取消和结果交付。
- `operation` 只在创建新 Entry 时使用。命中已有 Entry 时，后到的 `operation` 必须被忽略，不能替换正在执行的工作。
- Subscription 是 single-consume 的 noncopyable 值，不能被复制后由多个 Task 竞争同一个 stream。`value()` 或 `cancel()` 消费它；直接丢弃时 deinit 路径也必须安排 unsubscribe。
- Subscription 只交付一次成功或失败终值。内部使用单元素 `AsyncThrowingStream` 管理 continuation、Task cancellation 和 termination；这不把工作虚构成领域多值流。
- Consumer 不直接等待共享 `Task.value`，否则取消单个等待者时仍可能挂起到共享 Task 完成。

## Actor 拥有的状态

```text
entries: [Key: Entry]
nextConsumerId

Entry
├── token
├── underlyingTask
└── consumers: [ConsumerId: Continuation]
```

- `token` 是每次创建 Entry 时生成的私有引用身份，用对象恒等关系区分同 Key 的不同执行实例。它只需在旧回调仍可能到达期间保持唯一，不递增、不持久化，也不进入领域 Identity。
- `ConsumerId` 只在当前 Pool 实例内唯一，不是资源 Identity，也不对外持久化。
- Actor 是 `entries`、Consumer 集合和清理顺序的唯一写入者。
- `underlyingTask` 归 Entry 所有，而不是归第一个 Consumer 所有。
- Entry 不保存领域对象之外的第二份可变状态镜像。

## 执行与隔离

Actor 只执行登记、查找、订阅、取消和完成清理。网络、解码等重工作不能在 Actor 隔离域内运行。

Swift 6.2 下由一个 internal `@concurrent` runner 执行 `operation`，Pool 创建并持有普通 `Task`，但不使用 `Task.detached`。这样可以：

- 明确把重工作移出 Actor；
- 保留 Task cancellation、priority 和 task-local 传播；
- 避免把执行器选择暴露为公共扩展点。

Actor 创建 Task 后，在当前 Actor job 返回前完成 Entry 登记。Task 完成后只把 `Result<Output, Error>` 与 `(key, token)` 送回 Actor；结果分发仍由 Actor 统一完成。

## 状态转换

### 第一个 Consumer

```text
subscribe(key)
→ 创建 Entry token 并分配 ConsumerId
→ 创建 continuation
→ 创建 underlying Task
→ 写入 Entry
→ 返回 Subscription
```

### 后续 Consumer 命中

```text
subscribe(same key)
→ 复用当前 Entry
→ 只增加新的 Consumer continuation
→ 返回独立 Subscription
```

后到 Consumer 不获得底层 Task，也不能替换 operation。

### 工作完成

```text
finish(key, token, result)
→ 查找 Entry
→ token 不是当前 Entry 的实例：忽略旧完成事件
→ token 属于当前 Entry：先移除 Entry
→ 再向仍存活的 Consumer 发送终值并结束 stream
```

必须先移除 Entry，再恢复 Consumer。Consumer 恢复后可能立即用同 Key 发起新工作；若旧 Entry 尚未移除，新请求会错误加入已经完成的工作。

### 单个 Consumer 取消

```text
cancel(key, token, consumerId)
→ Entry 已移除或 token 已失效：幂等返回
→ 移除该 Consumer
→ 结束其 continuation
→ Entry 仍有 Consumer：底层工作继续
```

`WorkSubscription.value()` 使用 cancellation handler，在等待它的 Swift Task 被取消时回到 Actor 移除对应 Consumer。显式 `cancel()`、Subscription deinit 与 stream termination 走同一条幂等路径。单元素 stream 不允许以“正常结束但没有 Output”的状态泄漏到调用方。

完成与取消采用 **consumer-cancellation-wins-until-delivery**。这里的 delivery 不是函数机器指令层面的物理返回，而是 `value()` 的最终 cancellation check 这一线性化点：

- 最终检查已经观察到 Task cancellation：统一抛出 `CancellationError`，即使 Work Actor 已经发送、stream 已经缓冲了底层结果；
- 最终检查选择终值后才发生的 cancellation 不追溯改写，即使 Swift 函数尚未完成最后几条返回指令；
- cancellation path 在抛出前等待幂等的 Pool `cancel(key, token, consumerId)` 完成，避免 `value()` 已结束而最后一个 Consumer 仍暂时留在 Entry 中；
- 终值已经从 `value()` 返回后发生的取消不追溯改写结果；
- 显式 `cancel()` 返回时，该 Consumer 已经在 Work Pool Actor 上完成移除；
- Actor 上的 `cancel`、stream termination 与 `finish` 仍然必须幂等，只能结束 continuation 一次。最终 cancellation check 只决定 Consumer 观察到什么，不重新插入 Entry，也不改变其他 Consumer 的结果。

这条规则与单元素 `AsyncThrowingStream` 的取消行为一致，也让“共享工作刚完成、UI 同时消失”的 Consumer 稳定得到取消。实现必须把 stream 的无元素结束映射成明确错误：Task 已取消时是 `CancellationError`，其他情况下属于内部状态错误，不能泄漏成可选 Output。

Subscription 从注册开始就拥有 Consumer 的生命周期。调用方若暂时持有而不等待，代表它仍然需要该工作；丢弃 Subscription 则必须触发 unsubscribe，不能留下孤儿 Consumer。

### 最后一个 Consumer 离开

```text
remove last consumer
→ 先从 entries 移除 Entry
→ 再取消 underlying Task
→ 后续旧 finish 因 token/Entry 不匹配而被忽略
```

移除后立即到来的同 Key 请求会创建带新 token 的 Entry，不会加入正在取消的旧 Task。

`Task.cancel()` 是协作式信号，不承诺 operation 已经立刻停止。Network adapter 必须把信号传给 URLSessionTask；同步 ImageIO/CG 工作只能在可检查边界观察取消。测试验证取消信号与 Pool 状态，不用“函数已经瞬间退出”作为通用保证。

## 竞态不变量

首版测试必须证明：

- 同一 Key 同时订阅只启动一次 operation；
- 不同 Key 可以并发执行；
- 一个 Consumer 取消不会影响其他 Consumer；
- 最后一个 Consumer 取消会取消底层 Task；
- 等待 Task 在最终 delivery check 前取消时，该 Consumer 精确得到 `CancellationError`，包括结果已经缓冲的情况；
- cancellation 在 delivery check 后到达时保留已经选择的成功或失败；
- `value()` 已返回后再取消不会改写已经观察到的成功或失败；
- 完成与取消无论何种先后都只结束每个 continuation 一次；
- 旧 Entry 的完成不能删除或完成同 Key 的新 Entry；
- operation 同步式快速完成也不会早于 Entry 登记造成丢失；
- Consumer 恢复后立即重入同 Key 时会得到新工作；
- operation 成功和失败都清理 Entry；
- Pool 不在 Actor 中执行调用方重工作。

测试使用受控 continuation/gate 推进状态，不使用 `sleep`、执行顺序假设或真实网络。

## Priority 的首版边界

- 创建 Entry 时使用第一个 Consumer 明确传入的 priority；没有显式值时读取当前 Task priority。
- 首版不因低优先级 Consumer 离开而降低底层工作优先级。
- 首版也不承诺后加入的高优先级 Consumer 能动态提升已经运行的 Swift Task。Subscription 通过 stream 等待，不能依赖 `Task.value` 的隐式 priority escalation。
- Network 若未来需要同步调整 `URLSessionTask.priority`，Decoding 若未来需要可升级调度，都应通过一个经过单独讨论的内部 work control 契约实现，不能把领域控制塞进泛型 Pool。

这意味着 v1 的 priority 是“创建工作时的执行输入”，不是完整的动态调度系统。

普通 Task 只会继承创建 Entry 的第一个 Consumer 的 task-local 值。Work Pool 不允许据此把共享工作归属于该 Load；未来的 Profiler 必须使用显式 work identity，并分别关联所有 Consumer。

## 与 Pipeline 领域工作的关系

Pipeline 使用两个外层 Load Pool：

- `CachedImageLoadWorkIdentity` 协调完整 Cache-only Load，Output 是 `CacheLookup<ImageContainer>`；
- `NetworkImageLoadWorkIdentity` 在 Provider 准备出 Network Identity 后协调完整回源 Load，Output 是 `ImageContainer`。

两者拆分是领域所有权，不是 Work Pool 的特殊功能：Cache-only miss 之前尚没有 Provider Identity，Work Pool 不能自行猜测两种 Key 是否等价。没有对应 Cache 时 Pipeline 不创建空 Work；Network-capable Identity 可以退化为 Network Identity + pixel target + display scale + Processor identifiers。

Network 负责生成不可空的 `ImageNetworkRequestIdentity`，并始终使用 Network Work Pool。稳定相等的 Identity 共享 Entry；`.unique()` 为一次请求建立不会与其他请求相等的短生命周期 Entry。

Network Work Pool 的 Output 是 `EncodedImageData`。新 Entry 的 operation 在成功后生成一次 `EncodedDataWorkIdentity`，把它与响应 bytes 绑定，再由 Pool 将同一输出分发给全部 Consumer。这个细节保证共享一次网络工作的 Consumer 能继续共享 Decode Work；Work Pool 自己仍不理解或生成该领域 Identity。

Pipeline 使用 encoded snapshot、pixelTarget 与 displayScale 生成 `DecodeWorkIdentity`。Decode 使用自己的 Work Pool，不复用 `ImageNetworkRequestIdentity`。

Process Pool 使用 `DecodeWorkIdentity + ordered Processor identifiers` 合并整条加工链。两个外层 Load Identity 同样包含加工数组；没有缓存时，不同加工请求也不能合并完整 Load。Decoder/Network 身份不含加工数组，继续允许共享上游工作。

Work Pool 完成即移除 Entry，不保留终态。Pipeline 在外层 Load operation 内组合 Network、Decode 与 Process Subscription；因此不依赖跨阶段 Consumer 的恢复顺序，也不需要在中间值上附着终态表。顺序请求的结果复用属于 Cache endpoint，不属于 Work Pool。

Work Pool 不认识这些 Identity 的内部组成，也不允许一个实例读取另一个实例的 Entry。

公开 Consumer 取消时首先离开当前外层 Load Work。最后一个 Consumer 离开会取消该 Load operation；operation 随后退出当前 Store、Network、Decode 或 Process Subscription。只有对应内层 Work 也没有其他 Consumer 时，内层底层 Task 才会取消。

## 实施顺序

1. 实现单终值 `WorkSubscription` 及幂等取消；
2. 实现 Actor Entry、引用 token 与 Consumer 登记；
3. 实现 `@concurrent` operation runner 和完成回收；
4. 覆盖合并、独立取消、最后取消与旧 Entry 回调竞态；
5. 用多个不同的 Key/Output 测试实例证明泛型实现无领域耦合；
6. Cached Image Load、Network-capable Image Load、Network 与 Decoding 分别接入自己的实例。

## 本轮保留的问题

- 动态 priority escalation 的跨领域最小控制契约；
- Pool 级并发上限、公平性和背压；
- Progress、Preview 等多值事件是否复用另一套 broadcaster；
- Profiler 如何在不控制 Pool 的前提下观察排队、合并与取消。

这些问题不阻塞首版单终值共享工作实现，也不得通过预留万能 hook 提前进入 API。
