# KTX 2.0 兼容范围与验收方法

MipRelay 以 Khronos 正式发布的 **KTX 2.0 第 4 版（2.0.4）** 为交付基准。容器检查验证字节结构，像素转码和语义验证由对应的编解码器负责，WebGPU 上传另由设备能力决定。 [KTX 2.0 规范](https://registry.khronos.org/KTX/specs/2.0/ktxspec.v2.html)

| 范围 | 读写和验证方式 |
| --- | --- |
| 1D、2D、3D、立方体及四种数组形态 | MoonBit 读取 64 位 mip 索引、DFD、键值元数据和 SGD。校验拓扑、区间、对齐及可推导的块大小。重建容器可裁剪连续 mip，并保留编码字节 |
| Raw、Zstd、ZLIB | MoonBit 提供逐 mip 读取与有界解压。Raw 可按层、面、深度块直接读取区间。Zstd 和 ZLIB 校对解压长度后再取子资源 |
| ETC1S / BasisLZ | MoonBit 读取全局描述表和数据范围。裁剪 mip 时缩减 ImageDesc 表，保持原始码本与保留层的编码数据。像素转码委托 Khronos |
| UASTC LDR | 识别 DFD 并处理 Raw、Zstd 或 ZLIB 包装。保留原始编码块的重打包由 MoonBit 完成。需要 RGBA 或 GPU 编码数据时交给 Khronos 转码 |
| 自定义数据格式与扩展 | 可识别的 DFD 布局可用于结构检查和保留编码数据。像素解释取决于适用编码器。未知超压缩方案或描述版本返回明确的错误 |
| GPU 上传 | WebGPU 渐进适配器面向设备支持的二维 GPU 格式。3D 数组可检查、重建并读取数据，由本项目测试独立核对层及深度块次序 |

## 公开工具入口

```sh
moon build --target js --release --deny-warn
python tools/test-standards.py --ktx ktx
python tools/test-interop.py --ktx ktx
```

下面的命令在 Khronos `ktx` 位于 PATH 或 `MIPRELAY_KTX` 指定其路径时可直接运行。保留测试样本可传 `--output work/ktx2-samples` 给 `tools/test-standards.py`，使用空目录。

```sh
node tools/miprelay.mjs inspect-standard work/ktx2-samples/volume-zlib.ktx2
node tools/miprelay.mjs level-standard work/ktx2-samples/volume-zlib.ktx2 0 volume.bin
node tools/miprelay.mjs rewrite-standard work/ktx2-samples/basis-etc1s.ktx2 etc1s-tail.ktx2 1 2
node tools/miprelay.mjs transcode-standard etc1s-tail.ktx2 rgba8 tail-rgba.ktx2
node tools/miprelay.mjs validate-standard tail-rgba.ktx2
```

`extract-standard INPUT MIP LAYER FACE DEPTH OUTPUT` 使用从 0 开始的索引，DEPTH 表示深度块序号。带 `--target rgba8` 的命令使用 Khronos 转码并提取。ETC1S 提取省略目标时，由 Khronos 按通道数选择转码格式。`encode-standard` 提供 ETC1S 和 UASTC LDR 编码入口，`compress-standard` 提供 Zstd 与 ZLIB 超压缩入口。

`inspect-standard` 可仅读取元数据，默认上限 16 MiB。当前 CLI 将完整重写和 Khronos 适配输入限制在 128 MiB，逐 mip 解压输出限制在 64 MiB。MoonBit 检查二进制结构，重写以合法输入为前提。`validate-standard` 再调用 Khronos 检查格式语义。外部转码、编码和验证的能力取决于所用 Khronos 版本，本仓库互通基准使用 v4.4.2。 [KTX-Software v4.4.2](https://github.com/KhronosGroup/KTX-Software/tree/v4.4.2)

## 复审验证

测试覆盖 17 种有效样本、三类结构错误和一类 VkFormat／typeSize 语义错误。互通测试生成可由独立 Khronos 工具读取的样本，检查原文件和重写产物、比较保留层的编码字节，并核对提取或转码后的纹素。3D 数组用可审计的体纹理样本合成，Khronos 的验证报告只允许 GPU API 支持警告，提取结果与原始层／切片字节直接比对。浏览器用既有测试验证二维首画面、补载和文件版本一致性。
