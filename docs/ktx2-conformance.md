# KTX 2.0 兼容范围与验收方法

MipRelay 以 Khronos 正式发布的 **KTX 2.0 第 4 版（2.0.4）** 为交付基准。容器检查验证字节结构，像素转码和语义验证由对应的编解码器负责，WebGPU 上传另由设备能力决定。 [KTX 2.0 规范](https://registry.khronos.org/KTX/specs/2.0/ktxspec.v2.html)

| 范围 | 读写和验证方式 |
| --- | --- |
| 1D、2D、3D、立方体及四种数组形态 | MoonBit 读取 64 位 mip 索引、DFD、键值元数据和 SGD。校验拓扑、区间、对齐及可推导的块大小。重建容器可裁剪连续 mip，并保留编码字节 |
| Raw、Zstd、ZLIB | MoonBit 提供逐 mip 读取、有界解压与无损重新封装。Raw 可按层、面、深度块直接读取区间。Zstd 和 ZLIB 校对解压长度后再取子资源 |
| ETC1S / BasisLZ | MoonBit 读取全局描述表和数据范围。裁剪 mip 时缩减 ImageDesc 表，保持原始码本与保留层的编码数据。像素转码委托 Khronos |
| UASTC LDR | 识别 DFD 并处理 Raw、Zstd 或 ZLIB 包装。保留原始编码块的重打包由 MoonBit 完成。需要 RGBA 或 GPU 编码数据时交给 Khronos 转码 |
| 自定义数据格式与扩展 | 可识别的 DFD 布局可用于结构检查和保留编码数据。像素解释取决于适用编码器。未知超压缩方案或描述版本返回明确的错误 |
| GPU 上传 | WebGPU 渐进适配器面向设备支持的二维 GPU 格式。3D 数组可检查、重建并读取数据，由本项目测试独立核对层及深度块次序 |

## 公开工具入口

```sh
moon build --target js --release --deny-warn
python tools/test-standards.py --ktx ktx
python tools/test-interop.py --ktx ktx
python tools/test-package.py
```

下面的命令在 Khronos `ktx` 位于 PATH 或 `MIPRELAY_KTX` 指定其路径时可直接运行。保留测试样本可传 `--output work/ktx2-samples` 给 `tools/test-standards.py`，使用空目录。

```sh
node tools/miprelay.mjs inspect-standard work/ktx2-samples/volume-zlib.ktx2
node tools/miprelay.mjs level-standard work/ktx2-samples/volume-zlib.ktx2 0 volume.bin
node tools/miprelay.mjs rewrite-standard work/ktx2-samples/basis-etc1s.ktx2 etc1s-tail.ktx2 1 2
node tools/miprelay.mjs transcode-standard etc1s-tail.ktx2 rgba8 tail-rgba.ktx2
node tools/miprelay.mjs validate-standard tail-rgba.ktx2
```

`extract-standard INPUT MIP LAYER FACE DEPTH OUTPUT` 使用从 0 开始的索引，DEPTH 表示深度块序号。带 `--target rgba8` 的命令使用 Khronos 转码并提取。ETC1S 提取省略目标时，由 Khronos 按通道数选择转码格式。`encode-standard` 提供 ETC1S 和 UASTC LDR 编码入口，`compress-standard INPUT raw|zstd|zlib LEVEL OUTPUT` 使用 MoonBit 完成无损转换。Raw 使用等级 0，Zstd 使用 1–22，ZLIB 使用 1–9。ETC1S 可先用 `transcode-standard` 得到明确的纹素格式。重压缩会记录当前选项，保留 DFD、朝向、通道重排和应用元数据。可推导的旧版无尺寸 DFD 在重写时恢复平面字节数，自定义无尺寸描述会返回错误。

`inspect-standard` 可仅读取元数据，默认上限 16 MiB。当前 CLI 将完整重写和 Khronos 适配输入限制在 128 MiB，逐 mip 解压输出限制在 64 MiB。MoonBit 检查二进制结构，重写以合法输入为前提。逐级解压还检查编码长度、输出长度与编解码器校验结果。`validate-standard` 再调用 Khronos 检查格式语义。外部转码、编码和验证的能力取决于所用 Khronos 版本，本仓库互通基准使用 v4.4.2。 [KTX-Software v4.4.2](https://github.com/KhronosGroup/KTX-Software/tree/v4.4.2)

## 复审验证

测试覆盖 17 种有效样本、三类结构错误和一类 VkFormat／typeSize 语义错误。互通测试生成可由独立 Khronos 工具读取的样本，检查原文件和重写产物、比较保留层的编码字节，并核对提取或转码后的纹素。3D 数组用可审计的体纹理样本合成，Khronos 的验证报告只允许 GPU API 支持警告，提取结果与原始层／切片字节直接比对。浏览器测试验证二维首画面、补载和文件版本一致性。

无损输出测试将运行端的 `MIPRELAY_KTX` 指到不存在的文件，然后由测试侧的 Khronos 工具校验输出并比较原始纹素。覆盖 RGB8、3D、数组和 UASTC，以及丢失平面尺寸字段的旧式 ZLIB 与 UASTC 样例。`test-package.py` 解包实际交付 ZIP，在独立的 MoonBit 模块中导入根包、`standard`、`transform` 和 `mipmap`，检查源码、许可证和示例完整性。

## 边界复现

先运行 `moon build --target js --release --deny-warn`。以下命令从公开入口核对输出，可以单独复跑。

| 对象 | 复现命令 | 核对什么 |
| --- | --- | --- |
| HTTP 分段读取 | `node --test tools/test-range.mjs` | 本地 HTTP 服务返回真实的 206 响应。核对原资源最终 URL、强 ETag、总长度和最后一个字节。非法区间应在发出请求前被拒绝 |
| 大 mip 的预算 | `node tools/test-range-large.mjs`，需 Khronos `ktx` 在 PATH 或设置 `MIPRELAY_KTX` | Khronos 生成并验证 4097 × 4096 的 Zstd 纹理。逐字节核对 16 MiB 的预览，验证超过 64 MiB 的主 mip 未被安排读取。此项在 Node 中验证调度与字节，真实 GPU 上传另由浏览器测试验证 |
| 大文件数组层读取 | `python tools/test-cli-ranges.py --ktx ktx`，需支持稀疏文件的文件系统 | 从逻辑长度约 16 GiB 的稀疏文件提取编号 2147483648 的数组层，并读取跨越 4 GiB 位置的纹素。逐次记录真实文件读取区间，并检查失败时已有文件保持不变 |
| PVRTC 容器布局 | `python tools/test-pvrtc.py --ktx ktx`，另有 `moon test src/standard --target wasm-gc --deny-warn` | 核对 PVRTC1 两个方向各至少两个 64 位编码字的规则，以及 PVRTC2 的实际块数。若 mip 索引给出的长度与布局不符，容器读取应失败。[Khronos Data Format 1.4 第 24 章](https://registry.khronos.org/DataFormat/specs/1.4/dataformat.1.4.html) |
| 中断与恢复 | `node tools/test-browser.mjs`，需启用 WebGPU 的 Chromium 与 Playwright | 检查单级超限后旧预览仍可使用，并在分批请求中断后从上次成功的游标恢复 |

HTTP 验证器的资源作用域见 [RFC 9110 §8.8.1](https://www.rfc-editor.org/rfc/rfc9110.html#section-8.8.1)。

## 小尺寸 PVRTC1 的兼容导出

[KTX 的尺寸规则](https://github.khronos.org/KTX-Specification/ktxspec.v2.html#dimensions)要求 PVRTC1 的宽和高分别为 2 的幂。[Khronos Data Format 第 24 章](https://registry.khronos.org/DataFormat/specs/1.4/dataformat.1.4.html#PVRTC)规定 PVRTC1 在两个方向上各至少存储两个 64 位编码字，因此 4×4 乃至 1×1 的单幅图像都需要至少 32 字节。PVRTC2 没有这项最小块数要求。

KTX-Software v4.4.2 的 `ktx create` 会为 4×4 PVRTC1 写出 32 字节。[同版校验器](https://github.com/KhronosGroup/KTX-Software/blob/v4.4.2/tools/ktx/validate.cpp#L602-L613)对未超压缩的文件按 8 字节计算，导致 4005 和 4006，多级纹理还可能出现 4004。`validate-standard` 保留失败状态。遇到类似报错时仍需排查真实的偏移和长度错误，不能直接忽略错误码或截断原数据。

可交付 Zstd 或 ZLIB 文件时，保留原件并导出新的 KTX2。以下命令使用前面构建的 JS 和 PATH 中的 `ktx`，请在没有同名文件的工作目录运行。

```sh
python -c "from pathlib import Path; Path('words.bin').open('xb').write(bytes(range(32)))"
ktx create --raw --width 4 --height 4 --format PVRTC1_2BPP_UNORM_BLOCK_IMG words.bin small.ktx2
node tools/miprelay.mjs compress-standard small.ktx2 zstd 3 checked.ktx2 --verify
ktx validate checked.ktx2
ktx extract --raw --level 0 checked.ktx2 decoded.bin
python -c "from pathlib import Path; assert Path('decoded.bin').read_bytes()==Path('words.bin').read_bytes()"
```

`--verify` 对比容器尺寸、格式、层数和逐级解压后的块字节，再要求 `ktx validate` 对暂存副本返回成功。成功时报告 `verifiedLevels`，这里应为 1。校验失败或目标已存在时不会覆盖目标。缺少 `ktx` 时可用 `MIPRELAY_KTX` 指定其路径。不带 `--verify` 的普通无损重封装仍可独立运行。

`python tools/test-pvrtc.py --ktx ktx` 另用 Khronos 从 2bpp、4bpp、线性和 sRGB 的五级副本中逐级提取块数据，与各级的输入字节比对。该检验覆盖容器与无损重封装，未检验颜色解码、GPU 上传或必须使用 Raw 的下游应用。
