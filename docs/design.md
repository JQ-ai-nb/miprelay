# KTX2 读取和渐进加载设计

## 读取边界

文件开头 80 字节给出层级数与 DFD／键值元数据的位置。库先验证尺寸、层级容量、文件边界与元数据预算，再读取经过验证的前缀。mip 索引以 64 位表示，文件读入长度、网络请求和解压缓冲各自有预算。计算区间终点与图像体积时检查溢出。

KTX2 索引按 mip 0 至最小 mip 排列。像素区按相反顺序写入。库按块大小计算每级行数与存储长度，区分逻辑纹素尺寸和 GPU 复制需要的块对齐物理尺寸，并检验每级索引与布局是否一致。未超压缩的图像按数组层再按立方体面排列。Zstd 按完整 mip 解压，再从解压缓冲取单个面。格式依据见 [KTX2 规范的结构和 Level Index](https://github.khronos.org/KTX-Specification/ktxspec.v2.html)。

## 调度和提交

`Texture::plan_batch` 从最小待加载的 mip 逐级向 mip 0 选择连续区间。合并相邻请求时，间隙也计入传输预算。浏览器使用强 ETag 和 If-Match 锁定同一资源版本，校对 HTTP 206、Content-Range 和响应体长度。只有整批完成上传才扩大用于渲染的纹理视图。GPU 纹理从开始就按完整尺寸分配，分阶段节省的是首屏所需的网络、解压和上传工作量。

WebGPU 描述符按目标设备限制验证尺寸、图层数与压缩特性。写入采用 `GPUQueue.writeTexture`，层数据以紧密纹素块行提交。预览器处理朝向和通道重排，专用渲染器可以进一步解释色彩原色和预乘 alpha。参考 [WebGPU 规范](https://www.w3.org/TR/webgpu/)。

## 选择性读取层、面和深度块

源码版 0.4.0 的 `Container::plan_raw_reads` 适用于没有使用 KTX 超压缩的文件。调用方传入一组 mip、数组层、立方体面和深度块坐标，从元数据就能得到文件中需要读取的绝对区间，以及按原选择顺序排列的结果位置。重复选择重用同一段字节；相邻片段只有在合并后仍满足单请求上限时才合并。中间跳过的面和文件填充不会被顺带读入。纹素本身可以是 GPU 压缩块，返回原始块字节。使用 Zstd 或 ZLIB 超压缩的 mip 需要先解压，再提取切片。

MoonBit 接口每次最多接受 65,536 项。CLI 每次接受 1 至 4,096 项，单次读取和总输出各限 64 MiB，重复项也计入总输出。输出文件必须是新文件，标准输出的 JSON 给出每个片段的字节位置和长度。[用仓库样例核对字节数](reproduce.md#从立方体数组按指定顺序取面)

## 写出与兼容

从 0.5.0 起，`transform.plan_selections` 对 Raw、Zstd 和 ZLIB 都提供批量读取。传输预算统计所取区间，解压预算统计不同压缩 mip 解开后的总字节数，输出预算包含调用方重复选择的片段。CLI 对三项分别限制为 64 MiB。三项预算均不包含解析器元数据与编解码器的内部工作空间。远程使用者可逐次获取下一个所需区间，验证响应再推进游标。

图集矩形使用文件中存储的纹素坐标，不自动应用朝向或 swizzle。`plan_raw_region` 只接受未超压缩的单平面纹理。块格式需要对齐，右边和下边可到达不满整块的 mip 边缘。PVRTC 和未知布局不能按矩形提取。

源码版 0.6.0 的 `transform.plan_regions` 为每个选区分配独立输出位置。Raw 按文件偏移合并相邻或重叠的块行，再按块大小的整数倍分段，跳过选区间的空隙。Zstd 和 ZLIB 按 mip 分组，每组必须能在一次请求中读取整帧，解压后只复制选中的块行。压缩帧的传输量、解压量按不同 mip 计费，输出量按原顺序计入每个重复项。三项预算及单次请求默认各限 64 MiB。

调用方可以使用 `SelectionPlan.execute` 或逐段提供数据。选区、合并前的连续数据段、请求和复制片段各限 65,536 项，命令行最多接收 4,096 个选区。库对 Raw、Zstd 和 ZLIB 允许空选区列表和零预算。BasisLZ 即使传入空列表也需要先转码。

缩略层生成器接受直通 alpha 的 RGBA8。选择 sRGB 时先还原线性光，按像素与目标像素的重叠面积、alpha 权重过滤，再编码输出。奇数尺寸会保留边缘贡献。各层、各立方体面独立过滤，没有跨面接缝修正，也没有为法线贴图重新归一化。[sRGB 传递函数](https://www.w3.org/TR/css-color-4/#predefined-sRGB)

紧密的像素行可直接交给 `GPUQueue.writeTexture`。使用 `copyBufferToTexture` 或 `copyTextureToBuffer` 时，`Format::staging_layout` 计算对齐至 256 字节的行距，最后一行只计有效数据，并将实际分配长度再对齐至 4 字节。读取和打包的起点均为传入视图的零偏移。[WebGPU 缓冲区与纹理拷贝](https://www.w3.org/TR/webgpu/#abstract-opdef-validating-gputexelcopybufferinfo)

重打包把选中区间的第一层变成基准层，重算索引和对齐，并保留色彩描述、朝向和应用元数据。输出每层可以直接写出，或单独做带校验和的 Zstd 压缩。GPU 压缩纹素块保留原始字节。RGBA8 入口接受上游提供的连续像素数据和已生成的 mip 层。

通用离线变换在逐级解压预算内重算 mip 索引、写入新的超压缩方式与对齐。上述上传布局面向设备支持的单平面二维 GPU 格式。离线工具另有第 4 版容器处理接口，覆盖 1D、3D、ZLIB、ETC1S 与 UASTC LDR，并可按层、面和深度块取数据。ETC1S 裁剪时重写 SGD 描述索引。 [兼容矩阵](ktx2-conformance.md)

## 现有实现与项目范围

- libktx 提供跨语言可用的完整纹理工具链、压缩与转换。MipRelay 使用其作为独立判定器及可选 Basis 编解码后端，MoonBit 处理容器、重写和预算。 [KTX-Software](https://github.com/KhronosGroup/KTX-Software)
- KTX-Parse 提供 JavaScript 读写，Rust 的 ktx2 crate 提供纹理迭代读取。MipRelay 将预算、逐级上传和可选格式重打包置于同一套 MoonBit 公共接口。 [KTX-Parse](https://github.com/donmccurdy/KTX-Parse) · [Rust ktx2](https://github.com/BVE-Reborn/ktx2)
- MoonBit 的 three-mbt 已有接入外部 Three.js KTX2 Loader 的路径，mbt-filetype 可按文件签名识别 KTX2。MipRelay 的接口可直接由 MoonBit 读取纹素块、单面文件区间和调度计划，也可供不同渲染器集成。 [three-mbt](https://github.com/mizchi/three-mbt) · [mbt-filetype](https://mooncakes.io/docs/Mr-Houjie/mbt-filetype)
- three.mbt 已有 KTX2 加载器，MargoEngine 已实现 Range 渐进加载和显存调度。MipRelay 的同一容器索引也可用于离线体纹理读取、连续 mip 重写及浏览器首屏传输预算。 [three.mbt](https://github.com/moonbit-community/three.mbt) · [MargoEngine](https://www.npmjs.com/package/@margoengine/decoders)
