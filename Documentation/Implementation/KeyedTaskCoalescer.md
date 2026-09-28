# KeyedTaskCoalescer 实施方案

相关文档：[当前架构方向](../../ARCHITECTURE.md) · [Pipeline 技术架构](../Architecture/Pipeline.md) · [Network 技术架构](../Architecture/Network.md) · [Caching 技术架构](../Architecture/Caching.md) · [Decoding 实施方案](Decoding.md)

## 职责与接口

KeyedTaskCoalescer 按 Key 合并进行中的异步调用，并让每个调用者独立取消等待。它保持 internal，位于无 UI 的 Iris target；不解释领域 Identity、不缓存终局结果，也不承担排队、并发上限或多值事件广播。

调用者的一次参与由 run 的作用域表达：

```swift
let result = try await coalescer.run(key: key) {
    try await load(key)
}
```

run 接受可选的初始 TaskPriority，以及一个 @Sendable async throws operation。同 Key 有当前执行时，只加入等待；后来传入的 operation 和 priority 不替换原来的执行。

Key 必须在进入 run 前完成构造，并在本次执行完全退出前保持 equality/hash 稳定。Hashable & Sendable 本身不能保证一个引用对象的哈希字段不会原地变化。Network 不可合并的请求使用 .unique()，仍经过相同的取消和交付流程。

## 状态与所有权

```text
KeyedTaskCoalescer
└── executions: [Key: Execution]
    └── Execution
        ├── task
        └── waiters: [ObjectIdentifier: Continuation]

每次 run
└── Waiter
    ├── 私有单元素 stream
    └── continuation
```

Execution 自身的引用身份区别同 Key 的不同执行。完成和退出时比较字典中是否仍是该对象，无需另建空 token 或维护执行代数。

Waiter 自身的 ObjectIdentifier 用于注销本次等待，不需要递增编号。run 在整个等待期间持有 Waiter，defer 在退出前移除登记，因此标识不会在仍登记时被回收复用。它不是资源 Identity，也不持久化。

actor 是登记表、Execution 及等待者集合的唯一写入者。底层 Task 的协调闭包继承 actor 隔离，并在操作结束后回到 actor 完成分发。实际 operation 通过 @concurrent 边界执行，不占用协调 actor；普通 Task 保留初始优先级和 task-local 传播，不使用 Task.detached。Task 会持有协调器直到完成回收；取消并不承诺一个不响应取消的 operation 已经退出。

## 一次调用的完整生命周期

```text
run(key)
→ 检查调用者取消
→ 加入当前 Execution，或创建并登记一个新 Execution
→ 创建 Waiter 并登记 continuation
→ 设置 defer：离开本次等待
→ 等待私有 stream
→ 在最终交付检查点观察取消
→ 返回结果或抛出错误，defer 已完成清理
```

登记和 defer 设置之间没有 await。新执行的 Task 在当前 actor job 让出之前不能进入完成协调，因此立即完成的 operation 也不会丢失登记。

私有 AsyncThrowingStream 只承载一次终值。取消调用者 Task 会结束它自己的 stream 等待；run 恢复到 actor 后同步清理参与关系。无需独立的订阅句柄、销毁清理 Task、onTermination 回调或额外的取消清理 Task。

stream 正常完成时必定已经 yield 一个 Output，失败则 finish(throwing:)。无值结束只来自取消，并映射为 CancellationError，不暴露可选输出。

## 完成与取消

执行完成时：

1. 确认 executions[key] 仍是本次 Execution；旧执行晚到则忽略。
2. 先从字典移除，再向仍登记的 continuation 分发成功或失败，并结束 stream。
3. 清空本次执行的等待者集合。

移除先于分发，保证恢复的调用者立即发起同 Key 请求时会创建新执行。成功和失败都不留作结果缓存。

调用者退出时，defer 移除自己的等待者。如果该执行仍是字典中的当前执行，而且已没有等待者，就先移除执行，再取消底层 Task。其他等待者仍在时，底层工作继续。已经完成或被替换的执行不会影响新的登记。

取消与完成采用 caller-cancellation-wins-until-delivery：run 成功或抛出底层错误之前的最终 cancellation check 是交付检查点。检查前观察到取消，调用者得到 CancellationError，即使结果已缓冲；检查之后到达的取消不追溯改写所选择的结果。最终检查到返回或抛出之间没有 await 或测试回调。

最后等待者退出后，旧 operation 可能忽略取消继续运行。准确保证是“同 Key 至多有一个当前可加入的共享执行”，不是物理上永远只有一个任务。新执行可以开始，旧执行的晚到完成通过对象身份检查被拒绝。

## Pipeline 的五个实例

| 属性 | Key | Output |
| --- | --- | --- |
| cachedImageCoalescer | CachedImageLoadWorkIdentity | CacheLookup<ImageContainer> |
| imageCoalescer | NetworkImageLoadWorkIdentity | ImageContainer |
| networkCoalescer | ImageNetworkRequestIdentity | EncodedImageData |
| decodeCoalescer | DecodeWorkIdentity | ImageContainer |
| processCoalescer | ProcessWorkIdentity | ImageContainer |

各实例共享泛型实现，但不共享状态和领域规则；暂不建立独立 target。IrisCache、IrisPresentation 与 IrisAnimation 不直接操作协调器。

两个外层 Load 的区别来自领域所有权：Cache-only miss 前还没有 Provider Identity，协调器不能猜测它和 Network-capable Load 等价。没有配置对应缓存时不创建空缓存工作。

Network operation 在成功后创建一次 EncodedDataWorkIdentity，并把它与 bytes 一起交付；所有等待者收到同一个 encoded snapshot identity，才能继续共享 Decode。Data Store 每次独立读取创建新 snapshot identity，同一次外层缓存加载的调用者共享它。

Decode 按 encoded snapshot、pixel target 与 display scale 合并。Process 按 DecodeWorkIdentity 与有序 Processor identifiers 合并整条加工链。外层 Load identity 同样包括加工数组；不同加工链仍可共享兼容的 Network 和 Decode 工作。

外层 run 的 operation 内继续调用内层 run。取消某个公开调用者只结束它的外层等待；最后一位离开才取消外层 operation，随后通过正在等待的内层 run 或 Store 操作传递取消。内层仍有其他等待者时，其底层工作继续。各阶段的取消检查阻止迟到结果开启下一阶段或写入最终缓存。

## 初始优先级与上下文

新执行使用首个调用者显式传入的 priority，否则读取当前 Task priority。后来加入或离开的调用者不改变这一策略。stream 等待不依赖共享 Task.value 的隐式优先级提升。

普通 Task 继承首个调用者的 task-local 值，但这不代表共享执行归首个调用者独占。影响结果的上下文差异必须由领域合并身份正确表达。动态优先级提升、资源调度和可观测性仍需各自的实际需求，不进入本次整理。

## 回归验证

测试覆盖：

- 同 Key 重叠调用共享成功与失败，忽略后来的 operation；
- 不同 Key 并行，以及 operation 的同步工作不占用协调 actor；
- 无论首个还是后加入的调用者取消，其余调用者都可继续；
- 最后调用者退出时取消生产者，run 抛出前完成移除；
- 已取消的调用者不启动新工作；
- 已缓冲的成功或失败都服从最终取消检查；
- 已交付的成功和失败不被后续取消改写；
- 不响应取消的旧执行晚到时，不删除或完成同 Key 的新执行；
- 立即完成、顺序重入、成功和失败后的重新执行；
- 首个调用者确定初始优先级。

登记后和完成协调后的两个 internal 测试检查点用于确定性推进竞态。它们默认 nil，生产调用不传入；没有把它们扩展为事件或插件接口。测试不依赖 sleep、真实网络或任务调度顺序。

Pipeline、Cache、Processing 与 Prefetch 的现有测试继续验证分层合并和取消传播。
