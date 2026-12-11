# 来源与许可证

MipRelay 依据公开的 KTX2 和 WebGPU 规范实现，采用 Apache-2.0。KTX2 格式实现、调度及示例从本仓库开发。 [KTX2 规范](https://github.khronos.org/KTX-Specification/ktxspec.v2.html) · [WebGPU 规范](https://www.w3.org/TR/webgpu/)

- 运行依赖 `gaato/zstd@0.6.1` 用于逐层 Zstandard 编解码，Apache-2.0。它通过 `gaato/codec` 与 `gaato/codec_bytes` 复用编解码契约与字节流类型。 [Mooncakes 依赖](https://mooncakes.io/docs/gaato/zstd@0.6.1) · [源代码与许可文件](https://github.com/gaato/codecs.mbt)
- 运行依赖 `gaato/deflate@0.4.1` 提供 RFC 1950 ZLIB 编码和解码，Apache-2.0。 [Mooncakes 依赖](https://mooncakes.io/docs/gaato/deflate@0.4.1)
- Khronos KTX-Software v4.4.2 作为开发验证工具生成、验证和抽取样例，也作为可选运行时后端负责 Basis 编码、转码和语义验证，它的许可证和各组件声明见上游目录。样例纹素和 BC3 测试块来自本仓库的生成脚本。 [KTX-Software 许可证](https://github.com/KhronosGroup/KTX-Software/blob/v4.4.2/LICENSE.md)
- 浏览器测试使用 Playwright 驱动 Chromium，运行时加载器直接通过宿主 API 工作。 [Playwright 许可证](https://github.com/microsoft/playwright/blob/main/LICENSE)

构建出的 JS 或原生程序可能含有 Zstandard 派生代码。仓库与 MoonBit 发布包均附 [gaato/zstd 0.6.1 的 NOTICE](third_party/gaato-zstd-0.6.1/NOTICE.txt) 和 [Zstandard BSD 许可全文](third_party/gaato-zstd-0.6.1/Zstandard-BSD.txt)。转发编译产物时请一并保留适用声明。MipRelay 的四份纹理样例均由仓库中的输入生成器生成，未复制上游测试帧。
