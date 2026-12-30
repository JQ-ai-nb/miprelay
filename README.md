# MipRelay

MipRelay 是面向 MoonBit 和 WebGPU 的 KTX2 纹理读写与渐进加载库。网页模型预览器可以先加载低分辨率 mip，再按网络与解压预算补齐细节。资产构建工具也能从同一份纹理提取数组层或立方体面，或重新打包选定的 mip。

MoonBit 核心负责格式解析、64 位文件区间、纹素块布局、调度、解压及写出。Node 示例接入本地文件，浏览器示例接入 HTTP Range 和 WebGPU。库与示例通过 Khronos 工具生成的 KTX2 文件互通。

## 安装与验证 0.6.0

仓库按 MoonBit `1.0.0-rc3+59b6157b9` 验证。[主分支 CI](https://github.com/JQ-ai-nb/miprelay/actions/workflows/ci.yml?query=branch%3Amain) 检查当前提交。主分支已将 `RgbaMipStream` 和 `SelectionReader` 改为抽象类型，外部仍使用原有名称、工厂函数和方法。这个修复尚未发布到 Mooncakes，核对源码请使用主分支。

[Mooncakes 0.6.0](https://mooncakes.io/docs/JQ-ai-nb/miprelay@0.6.0) 支持批量读取同一图集中的重叠区域，也提供 RGBA8 缩略层生成、压缩纹理批量提取和 WebGPU 缓冲区传输接口。已有 MoonBit 工程可直接运行 `moon add JQ-ai-nb/miprelay@0.6.0`。

### 从空目录调用公开包

按[复现指南](docs/reproduce.md#固定编译器并检查当前提交)确认编译器版本。在空目录中创建以下三个文件，生成并核对一张 2×2 RGBA8 纹理的 1×1 缩略层。

`moon.mod`

```
name = "miprelay-demo/quickstart"
```

`moon.pkg`

```
import {
  "JQ-ai-nb/miprelay/mipmap",
}
pkgtype(kind: "executable")
supported_targets = "wasm-gc"
```

`main.mbt`

```moonbit
fn main {
  let red = b"\xff\x00\x00\xff"
  let pixels = red + red + red + red
  let mips = @mipmap.generate_rgba8(2, 2, pixels) catch {
    _ => abort("Could not generate mipmaps")
  }
  if mips.length() != 2 || mips[1] != red {
    abort("Unexpected thumbnail pixels")
  }
  println("Verified 2x2 to 1x1 RGBA8")
}
```

在该目录安装并运行。

```sh
moon add JQ-ai-nb/miprelay@0.6.0
moon run . --target wasm-gc --deny-warn
```

成功时输出 `Verified 2x2 to 1x1 RGBA8`。

### 验证发布包

在 MipRelay 仓库根目录运行以下命令。脚本创建独立的 MoonBit 工程，从公开注册表安装指定版本，检查双层纹理的裁剪、缩略图像素和图集区域的字节。最后一个用例按右、左、右的顺序提取三个重叠选区，只读取一帧 ZLIB，并逐字节验证返回的 24 字节。

```sh
python tools/test-package.py --registry --registry-version 0.6.0
```

[0.6.0 发布时的三平台匿名安装](https://github.com/JQ-ai-nb/miprelay/actions/runs/49308683435) · [0.6.0 发布时的源码 CI](https://github.com/JQ-ai-nb/miprelay/actions/runs/49307034255) · [完整复现指南](docs/reproduce.md) · [30 秒渐进加载实录（录于 0.5.0）](docs/media/miprelay-0.5.0-budget.mp4)

## KTX 2.0 容器兼容

新版以正式发布的 KTX 2.0 第 4 版为基准。MoonBit 的容器层覆盖一维、二维、三维、立方体和相应数组。它能用 DFD 和 64 位索引计算读取区间、提取子资源，在 Raw、Zstd、ZLIB 间无损转换，也能把 ETC1S／UASTC 的连续 mip 无损重组为新文件。ETC1S 重组会同步更新 SGD。Basis 转码、参考语义校验和可选编码入口调用 Khronos KTX-Software。网页渐进预览沿用预算化的二维 WebGPU 路径。 [兼容矩阵和复现命令](docs/ktx2-conformance.md)

## 快速运行

使用 MoonBit `1.0.0-rc3+59b6157b9` 和 Node.js 22+。用具备 WebGPU 的 Chromium 打开浏览器示例。

```sh
moon update
moon test --target js --deny-warn
moon build --target js --release --deny-warn
node tools/serve.mjs 8080
```

打开 [本地渐进预览](http://127.0.0.1:8080/)。页面先显示 16 × 16 预览，点击“加载完整分辨率”后加载至 256 × 256。也可切换 Zstd 或 BC3 示例。当前演示页可以分别设置每批传输和解压预算，并显示实际读取的区间数和字节数。选 Zstd 后，将两项预算分别设为 2414 和 4096 字节，可从首屏加载至 32 × 32。任意一项少 1 字节都会保留首屏，不发起新的纹理请求。

### 直接调用 MoonBit 库

只需 MoonBit 工具链即可运行纹理示例。

```sh
moon run src/asset-demo --target wasm-gc --deny-warn
```

示例写入 RGBA8、重新封装为 ZLIB，再按索引读取一个 mip 并输出对应的 Raw 缩略纹理。通过 [示例源码](src/asset-demo/main.mbt) 可查看如何导入公开 API。CI 也会解开发布包，在另一个独立模块中运行同一个示例。

修改源码后可运行 `python tools/test-package.py`，检查本地打包产物。要复核评委或用户实际下载的包，请使用上文带 `--registry` 的命令。

## 三个可复现的用法

| 用法 | 输入与运行 | 可核对的结果 |
| --- | --- | --- |
| 限带宽的网页预览 | 浏览器打开 `/` 或 `/?texture=zstd`，再点击加载完整分辨率 | Chromium 实测首屏 RGBA8 共读取 1,800／349,960 字节，Zstd 共读取 1,279／117,229 字节，均计入元数据。补载后可以看到 mip 0 |
| 提取环境贴图的单个面 | `node tools/miprelay.mjs face fixtures/array-cube.ktx2 1 1 4 face.bin` | 提取第 1 级 mip、第 1 个数组元素的 +Z 面，索引从 0 开始。读完元数据后仅需再读取 16 字节，内容与 Khronos 工具一致 |
| 产出低分辨率资产包 | `node tools/miprelay.mjs repack fixtures/preview.ktx2 2 3 zstd reduced.ktx2` | 得到 64 × 64、32 × 32、16 × 16 三层，验证程序用 Khronos 工具逐级解码并比较纹素 |

浏览器使用 Range 获取元数据和选中的 mip。后续响应须保持相同的最终资源 URL、强 ETag 和文件总长。整批解压预算与单个 mip 的缓冲上限独立，后者默认 64 MiB，可以通过 `createProgressiveTexture(remote, device, { maxDecodedLevelBytes })` 调低。单层过大时，已经显示的低分辨率预览仍可使用。详见[异常输入、读量与格式边界](docs/ktx2-conformance.md#边界复现)。

命令行写入指定的新文件。`inspect` 可查看格式、层数、压缩方式及每个 mip 的 64 位区间。

```sh
node tools/miprelay.mjs inspect fixtures/preview-zstd.ktx2
python tools/test-interop.py --ktx ktx
```

## 库接口

从 0.6.0 起，MoonBit 工程可通过 `JQ-ai-nb/miprelay/transform` 的 `@transform.plan_regions` 一次提取多块图标。Raw 只读选区并集，Zstd 和 ZLIB 对同一 mip 只解压一次。重复图标会按传入顺序重复输出。仓库中的 Node.js 命令 `tiles-standard` 提供了[同一张图集的两种读法](docs/reproduce.md#批量读取重叠图标)。

- 容器接口 `JQ-ai-nb/miprelay/standard` 负责 64 位 mip 索引、DFD、SGD 和子资源区间。变换接口 `JQ-ai-nb/miprelay/transform` 负责有界的逐层解压、mip 裁剪以及 Raw／Zstd／ZLIB 转换。
- `plan_raw_region` 可以选中一张图集里的矩形。命令行 `batch-standard` 读取未超压缩纹理时走精确区间；遇到 Zstd 或 ZLIB 时按选中的 mip 读取，同一层只解压一次。[批量提取示例](docs/reproduce.md#从立方体数组按指定顺序取面)
- `JQ-ai-nb/miprelay/mipmap` 可从原始 RGBA8 生成完整缩略层链，也能逐级输出。`Format::staging_layout` 可把紧密排列的纹素块转换为 WebGPU 命令编码器的带行填充数据，并从 GPU 回读结果中去除填充。[运行资产处理用例](docs/reproduce.md#运行源码版的资产处理用例)
- `read_header` 和 `open_prefix` 允许调用方先读取固定头，再按需补读元数据。`open_bytes` 用于完整字节源。
- `Texture::plan_batch` 优先选择小 mip，同时限制传输字节数、解压字节数和单次请求大小。`Texture::image_in_file` 为未超压缩的数组层和立方体面提供单独文件区间。
- `Texture::decode_level` 对 Zstd 帧设置窗口与输出上限，`webgpu_texture` 和 `webgpu_copy` 提供设备特性检查、复制行距和物理块尺寸。
- `write_rgba8` 将已有 RGBA8 像素打包成纹理。`repack` 保留指定 mip 区间和像素数据，可切换无超压缩与 Zstd。

以上 WebGPU 和旧版读写接口用于具有明确 VkFormat 的单平面 2D、2D 数组、立方体及立方体数组。格式表提供 RGBA8、BGRA8、部分单通道和浮点格式，以及 BC、ETC2/EAC、ASTC LDR 的 WebGPU 映射。浏览器上传取决于适配器实际启用的格式特性。带 Basis 码流的资产可用 `transcode-standard` 转为目标 GPU 格式。

## 验证与来源

在仓库根目录执行。全后端脚本使用 Python 3 和与当前平台匹配的 C 工具链。Windows 需要 MSVC 和 Windows SDK，见 [Windows 原生测试](docs/reproduce.md#windows-原生测试)。脚本核对编译器，执行格式及接口检查，并在 JS、Wasm、Wasm-GC、Native 上分别运行 Debug 和 Release 的严格检查、构建与测试。外部互通测试还需 Node.js 和 Khronos KTX-Software 4.4.2。

```sh
moon update
python tools/test-backends.py
python tools/test-package.py
node --test tools/test-range.mjs
node tools/test-range-large.mjs
python tools/test-interop.py --ktx ktx
python tools/test-standards.py --ktx ktx
python tools/test-pvrtc.py --ktx ktx
python tools/test-cli-ranges.py --ktx ktx
python tools/test-asset-pipeline.py --ktx ktx
```

对含小尺寸 PVRTC1 层的文件，`compress-standard ... --verify` 会在写出新文件前逐级比对纹理块，并用 Khronos 校验副本。原文件的严格校验结果会保留。[复现 PVRTC1 兼容导出](docs/ktx2-conformance.md#小尺寸-pvrtc1-的兼容导出)

Chromium 集成测试使用 Playwright 并需要启用 WebGPU 的适配器。安装 Playwright 和 Chromium 后执行 `node tools/test-browser.mjs`。测试也可以通过 `MIPRELAY_PLAYWRIGHT` 和 `MIPRELAY_CHROMIUM` 指定现有安装。

详见 [设计与兼容范围](docs/design.md)、[样例生成方法](fixtures/README.md) 和 [许可证及来源](THIRD_PARTY_NOTICES.md)。项目采用 Apache-2.0 许可证。
