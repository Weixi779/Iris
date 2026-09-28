# 图片加工

`ImageProcessor` 位于 `Iris` Core，表达一个有稳定身份的异步静态图片变换。请求持有有序数组；Pipeline 在 Decoder 完成降采样之后执行整条链，再将最终静态图片写入 Image Cache。默认链为空，不增加加工工作。

```swift
let processor = ImageProcessor(identifier: "com.example.avatar.v1.radius-12") { image in
    // makeAvatar 由工程实现：不修改输入，返回带正确 display scale 的新静态图片。
    try await makeAvatar(image)
}
let request = ImageRequest(url: url, processors: [processor])
let container = try await pipeline.image(for: request)
```

首版提供自定义加工入口，具体裁切、圆角或滤镜由工程实现。`pixelTarget` 继续约束 Decoder 的输出；Processor 自己决定后续像素变换，并对返回图片的几何与倍率负责。

## 身份与共享

- `identifier` 必须包含操作命名空间、算法版本及所有影响结果的参数。相同 identifier 承诺操作可互换，不能依赖未编码的可变状态，也不能使用进程地址、`hashValue` 或临时认证信息。
- `ImageRequest` 按 URL、pixel target、display scale 与有序 Processor identifiers 判等。闭包不参与比较；identifier 在构造 Processor 时固定。
- Image Cache Key 自动追加完整 identifier 数组，顺序不同或参数不同形成独立结果。数组不通过字符串分隔符拼接，避免组合歧义。Data Cache Key 不包含加工身份，始终存原始 encoded bytes。
- 完整 Load Identity 也包含加工数组，即使没有配置缓存，不同加工请求仍会独立执行。
- Network 和 Decode Identity 不含加工数组，兼容请求可以共享上游工作。独立 Process Coalescer 按 `DecodeWorkIdentity + ordered identifiers` 合并整条加工链；不做公共前缀共享，也不缓存中间图片。
- 操作不能修改输入图片，其他链可能同时使用同一份解码结果。操作可以并发执行，没有主线程保证。

## 错误、动画与取消

网络数据解码成功后，Pipeline 先尝试写入 Data Cache，再加工。普通写盘错误仍按既有规则报告并继续；加工失败保留已经写入的原始数据，不写 Image Cache，也不交付未加工结果。下一次原图请求可复用数据缓存。解码失败仍不会回写数据。

普通加工错误包装为 `ImageProcessingError.failed`，包含失败 Processor identifier 与原始错误。前一步失败后，不执行后面的 Processor。`CancellationError` 保持取消语义，不包装成加工错误。

首版只加工静态图。非空加工链遇到 `.animated` 或系统可识别的动画图片时抛出 `unsupportedAnimation`；Processor 返回系统动画图片时抛出 `animatedOutput`。自定义 opaque 图片仍由操作实现保证静态合同。空加工链完整保留动画及其 Source/Session，不把动画静默降为 poster。

共享工作沿用 KeyedTaskCoalescer 的独立等待与取消规则。只取消当前 Consumer；最后一个 Consumer 离开才取消底层加工 Task。每一步调用前后检查取消；不可中断的同步像素工作需自行结束，迟到结果不再写入最终缓存。

## 展示与验证

`IrisPresentation` 的 resolved-request 入口原样接收加工链，Presentation Load Identity 包含 identifier 数组。同 URL 变更加工链会重新加载；URL convenience 仍默认不加工。

验收覆盖：降采样后有序执行、最终缓存命中跳过加工、不同顺序/身份的缓存隔离、加工失败保留原始数据、无缓存时完整 Load 的合并与分流、输入/输出动画拒绝、加工过程取消，以及展示身份变化。
