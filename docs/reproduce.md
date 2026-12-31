# MipRelay 复现指南

## 固定编译器并检查当前提交

使用 MoonBit `1.0.0-rc3+59b6157b9`、Python 3、Git、Node.js 22+ 和对应平台的 C 工具链。运行[官方安装程序](https://www.moonbitlang.com/download/)前设置环境变量 `MOONBIT_INSTALL_VERSION=1.0.0-rc3+59b6157b9`。已有其他版本时，可用独立的 `MOON_HOME`，并将它的 `bin` 目录置于当前终端的 PATH 首位。运行 `moon version --all` 应看到 `moonc v1.0.0-rc3+59b6157b9`。

```sh
git clone https://github.com/JQ-ai-nb/miprelay.git miprelay-release
cd miprelay-release
git rev-parse HEAD
moon update
python tools/test-backends.py
python tools/test-package.py
```

用 `git rev-parse HEAD` 的完整提交号对照[主分支 CI](https://github.com/JQ-ai-nb/miprelay/actions/workflows/ci.yml?query=branch%3Amain)。[检查脚本](../tools/test-backends.py)验证编译器版本，运行 `moon fmt --check`、`moon info` 和各目标的 `moon info --target`。接着对 JS、Wasm、Wasm-GC、Native 分别以 `--debug` 和 `--release` 执行 `moon check`、`moon build`、`moon test`，每步均加 `--deny-warn`。每组应至少通过原有 71 项测试。JS 专用的 `bridge` 在 `moon info --target js` 中会显示相对默认 Wasm 目标的接口差异。

0.6.1 用抽象类型表示 `RgbaMipStream` 和 `SelectionReader`。调用方仍可显式声明这两个类型并使用原来的方法。上面的最后一条命令将当前提交打包，在临时目录解压后用独立模块调用。

### 复核 14 字节与 24 字节的选择结果

在仓库根目录单独运行以下测试。

```sh
moon test src/transform/regions_test.mbt --target wasm-gc --release --deny-warn --filter "two compressed mips supply repeated tiles from different layers and depth slices"
```

- **14 字节**　[体纹理用例](../src/transform/regions_test.mbt)分别用 ZLIB 和 Zstd 读取两个 mip，共解压 152 字节。损坏的第二帧被拒绝，重试时读取位置保持不变。最终按 6、1、1、6 字节拼接并逐字节比较。
- **24 字节**　[外部模块用例](../tools/test-package.py)显式声明两个抽象类型，验证缩略层迭代和矩形读取。重叠选区来自同一个 mip，三个选区各占 8 字节。当前源码包和公开包都要通过这个用例。

## 从公开注册表验证 0.6.1

在仓库根目录执行以下命令。这个步骤从 Mooncakes 安装指定版本，独立于上一步构建的本地包。

```sh
python tools/test-package.py --registry --registry-version 0.6.1
```

验证程序在临时目录创建独立模块，从公开注册表安装 [JQ-ai-nb/miprelay@0.6.1](https://mooncakes.io/docs/JQ-ai-nb/miprelay@0.6.1)。它检查双层纹理的 ZLIB／Zstd 转换、重复选择时的输出顺序、缩略图字节和 2×2 图集区域的 GPU 暂存布局。最后一个用例从 3×1 的 RGBA8 图集中按右、左、右的顺序取三个 2×1 矩形，核对只读一帧 ZLIB、解压 12 字节、按序输出 24 字节。成功时标准输出的最后两行如下。

```text
Consumer: three overlapping tiles, one ZLIB frame, 24 ordered bytes
Verified JQ-ai-nb/miprelay@0.6.1 from the public registry
```

核对同一提交的两项验证时，请对照两次运行的完整提交号。[源码 CI](https://github.com/JQ-ai-nb/miprelay/actions/workflows/ci.yml) 测试当前提交构建的包，并用前一版 0.6.0 做兼容性回归。[三平台公开包验证](https://github.com/JQ-ai-nb/miprelay/actions/workflows/registry-consumer.yml) 在发版后运行，请确认输入版本为 `0.6.1`。

## 从立方体数组按指定顺序取面

在当前源码根目录运行以下命令，使用随仓库提供的双立方体纹理。请选一个尚不存在的输出文件名。

```sh
moon update
moon build --target js --release --deny-warn
node tools/miprelay.mjs batch-standard fixtures/array-cube.ktx2 picked.bin 1:1:4:0 1:1:3:0 1:1:4:0
```

这三项都选择 mip 1、索引为 1 的立方体，依次取 4、3、4 号面。每个面 16 字节。3 号面和 4 号面在文件中相邻，程序读取 268 字节元数据后只需读取一个 32 字节区间，然后按给定顺序写出 48 字节。输出是紧密拼接的原始面数据。对照时，用 `extract-standard` 分别提取这两个面，按 4、3、4 的顺序拼接即可逐字节比较。非相邻图层及 64 位文件位置可用 `python tools/test-cli-ranges.py` 复核。

## 运行源码版的资产处理用例

在仓库根目录执行。验证脚本在临时目录自备图像，可重复运行。加上 `--ktx /path/to/ktx` 还会用 Khronos 工具验证产物并逐字节比对基础层。

```sh
moon update
moon build --release --target js --deny-warn
python tools/test-asset-pipeline.py
```

| 用法 | 实测结果 |
| --- | --- |
| 从美术资产生成缩略层 | `make-mips` 从 5×3 RGBA8 生成 5×3、2×1、1×1 三层。另一个黑白各半样本的 1×1 结果在 sRGB 模式为 188，在 linear 模式为 128。两者的 alpha 都为 255 |
| 只读取图集中的图标 | 测试在 5×3 基础层选中左上角坐标 (1,1)、大小 2×2 的区域，索引之后只读两段、每段 8 字节，输出与原图对应的四个像素逐字节相同 |
| 从压缩文件取多项 | 将同一资产转为 ZLIB 后，选取第 2、0、2 级。只读两个压缩区间，合计解压 64 字节，中间的第 1 级未读取；输出保留重复项和原顺序 |

输入 `my.rgba` 须为紧密排列的 5×3 RGBA8 原始像素（60 字节）。没有自己的图像时，可在仓库根目录生成一份固定样本。若文件已存在，示例会停止并保留原文件。

```sh
python -c "from pathlib import Path; Path('my.rgba').open('xb').write(bytes(range(60)))"
```

在同一目录执行以下命令，输出请使用新文件名。

```sh
node tools/miprelay.mjs make-mips my.rgba 5 3 srgb atlas.ktx2
node tools/miprelay.mjs region-standard atlas.ktx2 0 0 0 0 1 1 2 2 tile.rgba
node tools/miprelay.mjs compress-standard atlas.ktx2 zlib 6 atlas-zlib.ktx2
node tools/miprelay.mjs batch-standard atlas-zlib.ktx2 parts.bin 2:0:0:0 0:0:0:0 2:0:0:0
```

区域读取会写出 16 字节的 `tile.rgba`。最后一条命令应报告 `requests` 为 `2`、`decodedBytes` 为 `64`，并按 mip 2、0、2 的顺序写出 68 字节的 `parts.bin`。

GPU 使用者可在配有 WebGPU 的 Chromium 环境执行 `node tools/test-browser.mjs`。其中的回读用例用 1,284 字节的暂存缓冲上传两张 3×3 的 R8 图像，在 GPU 上独立替换第二层的一行，再将数据读回并核对全部 18 个字节。

### 批量读取重叠图标

使用当前源码构建 JS 后，沿用上一节生成的两个文件。在第 0 级选两个重叠的 2×2 图标，中间插入第 2 级缩略图，最后重复第一个图标。参数依次是 `mip:层:面:深度块:x:y:宽:高`，矩形坐标和宽高以纹素计。

```sh
node tools/miprelay.mjs tiles-standard atlas.ktx2 raw-tiles.bin 0:0:0:0:2:1:2:2 2:0:0:0:0:0:1:1 0:0:0:0:1:1:2:2 0:0:0:0:2:1:2:2
node tools/miprelay.mjs tiles-standard atlas-zlib.ktx2 zlib-tiles.bin 0:0:0:0:2:1:2:2 2:0:0:0:0:0:1:1 0:0:0:0:1:1:2:2 0:0:0:0:2:1:2:2
python -c "from pathlib import Path; a=Path('raw-tiles.bin').read_bytes(); assert len(a)==52 and a==Path('zlib-tiles.bin').read_bytes() and a[:16]==a[-16:]"
```

两次输出均按 16、4、16、16 字节拼接。索引解析后，Raw 读取 3 段、合计 28 字节。ZLIB 读取 2 段、解压 64 字节。二者都跳过第 1 级。用 `python tools/test-asset-pipeline.py` 可以额外核对 Zstd、原始像素和失败时的文件保护。

## 观察预算对真实下载的影响

[观看 30 秒 Chromium 实录（录于 0.5.0）](media/miprelay-0.5.0-budget.mp4)。视频在本地运行仓库的 Zstd 样例，屏幕上的请求计数只统计每次点击后向纹理文件发出的 HTTP Range 请求，首屏已读取的字节另外显示。下表给出复现时可以逐项核对的结果。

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

在开发者工具的网络面板中筛选 `preview-zstd.ktx2`。第三次点击应出现 `Range: bytes=1279-3692`，服务器返回 HTTP 206。此时连同首屏共读取 3,693 字节。点击“加载完整分辨率”即可补齐 mip 0。这里的字节数取决于本仓库的样例。整批额度和单 mip 缓冲上限的语义见[设计说明](design.md)。

## 复核容器和渲染结果

- 运行 `moon test --target wasm-gc --deny-warn`。当前源码还会用带填充间隙的 R8 纹理检查分段读取，用尺寸不规则的双层体纹理检查裁剪后每一层和深度切片的字节。可切换 `js`、`wasm`、`native` 目标，native 需要该平台支持的 C 工具链。
- 如已安装 Khronos KTX-Software 4.4.2 并完成前面的 JS 构建，运行 `python tools/test-standards.py --ktx ktx`，可复查 17 类输入的容器及重组结果。Basis 像素转码的外部依赖和 PVRTC1 小尺寸验证限制见[兼容矩阵](ktx2-conformance.md)。
- 如已安装 Playwright 及支持 WebGPU、BC3 的 Chromium，运行 `node tools/test-browser.mjs`。浏览器用例观察实际网络请求，并抽取屏幕上的像素与样例纹素换算的颜色逐点比较。
- [主分支的公开包复验工作流](https://github.com/JQ-ai-nb/miprelay/actions/workflows/registry-consumer.yml)在 Linux、macOS、Windows 上分别创建新的匿名 MoonBit 环境，默认安装 0.6.1，并用 Wasm-GC 运行独立工程。需要比较历史版本时可以修改版本输入。该工作流只读，没有发布步骤。

## Windows 原生测试

在 Windows x64 上安装 MoonBit、Visual Studio Build Tools 的“使用 C++ 的桌面开发”组件及 Windows SDK。打开 x64 开发者 PowerShell，在仓库根目录运行以下命令。`MOON_CC` 只对当前 PowerShell 会话生效。在同时安装了 MinGW 的环境中，显式指定 `cl.exe` 可避免选错 C 编译器。

```powershell
$env:MOON_CC = 'cl.exe'
moon update
python tools/test-backends.py --target native
```

若使用独立解压的 MSVC，可将 `MOON_CC` 改为 `cl.exe` 的绝对路径。需要同时配置该工具链的 `PATH`、`INCLUDE`、`LIB`，并保证 `lib.exe`、`link.exe` 来自对应的 x64 目录。参见 [Moon 的编译器选择逻辑](https://github.com/moonbitlang/moon/blob/ccd306a/crates/moonutil/src/compiler_flags.rs#L821-L840) 和 [Microsoft 命令行构建说明](https://learn.microsoft.com/cpp/build/building-on-the-command-line)。[CI 配置](../.github/workflows/ci.yml) 包含独立的 Windows MSVC 测试任务。

## 历史版本

[0.6.0 源码](https://github.com/JQ-ai-nb/miprelay/tree/17e2bb8e4d7cde93d4b05568b067a5c5e0c37cf2) · [源码 CI](https://github.com/JQ-ai-nb/miprelay/actions/runs/49307034255) · [三平台安装](https://github.com/JQ-ai-nb/miprelay/actions/runs/49308683435)。该版公开 ZIP 的 SHA-256 为 `ba4a5740dd7a0fc7c263e177a1470aded6397106c204f62c488dbff241f0ed58`。

[0.5.0 发布源码](https://github.com/JQ-ai-nb/miprelay/tree/9981c8eca44228e877a673a8a1dc9b51fec5719a) · [0.5.0 源码 CI](https://github.com/JQ-ai-nb/miprelay/actions/runs/48739613977) · [0.5.0 三平台安装结果](https://github.com/JQ-ai-nb/miprelay/actions/runs/48764990968)

[0.3.0 的发布源码与当时的验证记录](https://github.com/JQ-ai-nb/miprelay/tree/dadca6323ab019bd70f59c06cad84ebd7f536079)仍可查阅。[0.3.0 三平台安装结果](https://github.com/JQ-ai-nb/miprelay/actions/runs/48737799100)
