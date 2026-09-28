# 图片预取

`ImagePipeline.prefetch(_:maxConcurrentRequestCount:)` 提供一次可等待、可取消的批次。调用方通过 Swift Task 管理它的生命周期；首版不添加长期驻留的增量队列、全局预取器或列表索引适配。

```swift
let task = Task {
    try await pipeline.prefetch(requests, maxConcurrentRequestCount: 2)
}
// 需要停止这批预取时调用 task.cancel()。
let results = try await task.value
```

## 行为

- 复用 `image(for:)`，因此缓存查询、Provider preparation、网络、解码、加工、回写与错误降级完全走现有链路。想预热后续可见图片，应传入同样的 pixel target、display scale 和 Processor 数组。
- 每批按完整 Request 去重，不只按 URL 去重；结果保留首次出现顺序。不同 batch 由现有 KeyedTaskCoalescer 合并兼容的进行中工作。
- 默认最多同时加载 2 个不同请求；上限必须大于零。每完成一个才启动下一个，限制覆盖完整 Load，不只限制网络。多个批次各自拥有上限，不构成 Pipeline 全局调度器。
- 使用结构化 TaskGroup，不创建脱离批次生命周期的额外下载队列。子任务以 utility 作为启动优先级提示，不承诺严格后台调度或运行中的动态优先级提升。
- 单张失败存入 `ImagePrefetchResult.result`，批次继续；空批次返回空数组。调用方应读取失败结果；磁盘读写失败仍通过 Pipeline 的缓存故障回调或系统日志报告。
- 成功只表示这次加载完成。实际缓存准入、淘汰和保留由 Store 决定；无缓存配置时不能保证预热收益。动画默认只准入 encoded Data Cache。返回结果不持有加载出的 ImageContainer。

## 取消

调用方 Task 取消后，批次停止调度剩余请求，取消在途子任务，并抛出 `CancellationError`。每个子任务只退出自己的 Pipeline Consumer；共享工作的其他可见请求继续。只有最后一个 Consumer 离开，底层共享任务才收到取消。

批次等待子任务退出，但不承诺同步像素工作或不响应取消的自定义 Provider 立即中断。已完成的缓存写入不回滚。某张图片自身抛出取消、但调用方批次没有取消时，该错误作为这张图片的失败结果返回。

## 验收

测试覆盖批次去重与结果顺序、并发上限、单张失败继续、加工变体预热、取消排队与在途 Consumer、取消预取后可见请求继续成功、空批次及非法上限、启动前取消。
