# MipRelay 复现指南

## 安装已经发布的 0.3.0

准备 MoonBit 1.0 RC1 或兼容版本、Python 3、Git 和网络。在空目录运行以下命令。本段固定到 [0.3.0 发布提交](https://github.com/JQ-ai-nb/miprelay/tree/dadca6323ab019bd70f59c06cad84ebd7f536079)。

```sh
git clone https://github.com/JQ-ai-nb/miprelay.git miprelay-release
cd miprelay-release
git checkout --detach dadca6323ab019bd70f59c06cad84ebd7f536079
python tools/test-package.py --registry
```

验证程序创建独立 MoonBit 模块，从公开注册表解析 [JQ-ai-nb/miprelay@0.3.0](https://mooncakes.io/docs/JQ-ai-nb/miprelay@0.3.0)，然后输入自备的 3 × 2 双层 RGBA8 纹理，执行 ZLIB 编码、裁剪 mip、Zstd 编码。只有两个图层的字节都正确才会显示以下结果。

```text
Consumer: 3x2 two-layer RGBA8 -> ZLIB -> cropped Zstd, both layers match
Verified JQ-ai-nb/miprelay@0.3.0 from the public registry
```

[该提交的公开 CI](https://github.com/JQ-ai-nb/miprelay/actions/runs/48734496700) 在 JS、Wasm、Wasm-GC 和 Linux native 上各通过 31 项测试。发布 ZIP 的 SHA-256 为 `660bdb4ad6042f54f6654288ebfbcc058d224ebf3d74ed7e991c8a534ca3e159`。

## 从立方体数组按指定顺序取面

在当前源码根目录运行以下命令，使用随仓库提供的双立方体纹理。请选一个尚不存在的输出文件名。

```sh
moon update
moon build --target js --release --deny-warn
node tools/miprelay.mjs batch-standard fixtures/array-cube.ktx2 picked.bin 1:1:4:0 1:1:3:0 1:1:4:0
```

这三项都选择 mip 1、索引为 1 的立方体，依次取 4、3、4 号面。每个面 16 字节。3 号面和 4 号面在文件中相邻，程序读取 268 字节元数据后只需读取一个 32 字节区间，然后按给定顺序写出 48 字节。输出是紧密拼接的原始面数据。对照时，用 `extract-standard` 分别提取这两个面，按 4、3、4 的顺序拼接即可逐字节比较。非相邻图层及 64 位文件位置可用 `python tools/test-cli-ranges.py` 复核。

## 观察预算对真实下载的影响

本段使用包含“按预算加载一批”按钮的源码版本。在该工作目录执行以下命令，需要 Node.js 22+ 和支持 WebGPU 的 Chromium。

```sh
moon update
moon build --target js --release --deny-warn
node tools/serve.mjs 8080
```

打开 [Zstd 样例](http://127.0.0.1:8080/?texture=zstd)。同一份 256 × 256 纹理会先以 16 × 16 显示，累计读取 1,279／117,229 字节，含文件头和索引。在同一页面按下表顺序输入，然后点击“按预算加载一批”。

| 传输预算（字节） | 解压预算（字节） | 在这个样例中应看到 |
| ---: | ---: | --- |
| 2,413 | 4,096 | 读 0 个区间，仍显示 16 × 16 |
| 2,414 | 4,095 | 读 0 个区间，仍显示 16 × 16 |
| 2,414 | 4,096 | 读 1 个区间，传输 2,414 字节，解压后 4,096 字节，显示 32 × 32 |

还可以在开发者工具的网络面板查看实际的 `Range` 请求。点击“加载完整分辨率”即可补齐 mip 0。这里的字节数取决于本仓库的样例。整批额度和单 mip 缓冲上限的语义见[设计说明](design.md)。

## 复核容器和渲染结果

- 运行 `moon test --target wasm-gc --deny-warn`。当前源码还会用带填充间隙的 R8 纹理检查分段读取，用尺寸不规则的双层体纹理检查裁剪后每一层和深度切片的字节。可切换 `js`、`wasm`、`native` 目标，native 需要该平台支持的 C 工具链。
- 如已安装 Khronos KTX-Software 4.4.2 并完成前面的 JS 构建，运行 `python tools/test-standards.py --ktx ktx`，可复查 17 类输入的容器及重组结果。Basis 像素转码的外部依赖和 PVRTC1 小尺寸验证限制见[兼容矩阵](ktx2-conformance.md)。
- 如已安装 Playwright 及支持 WebGPU、BC3 的 Chromium，运行 `node tools/test-browser.mjs`。浏览器用例观察实际网络请求，并抽取屏幕上的像素与样例纹素换算的颜色逐点比较。
- [公开包复验工作流](../.github/workflows/registry-consumer.yml)在 Linux、macOS、Windows 上分别创建新的匿名 MoonBit 环境，安装手动指定的公开版本（默认 0.3.0），用 Wasm-GC 运行独立消费工程。该工作流只读，没有发布步骤。
