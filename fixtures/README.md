# 样例纹理

四份 KTX2 文件由自有生成脚本的确定性字节输入，经 Khronos `ktx create` 4.4.2 打包并验证。

| 文件 | 格式与用途 |
| --- | --- |
| `preview.ktx2` | 256 × 256 RGBA8，九级 mip，渐进首屏 |
| `preview-zstd.ktx2` | 和上面相同的纹素，各级单独使用 Zstd |
| `array-cube.ktx2` | 两个立方体、每个六个面和两级 mip，用不同颜色验证图层和面顺序 |
| `bc3.ktx2` | 8 × 8 BC3 红色块，四级 mip，验证块行对齐与 GPU 采样 |

```sh
python tools/make-fixtures.py --ktx ktx
moon build --target js --release
python tools/test-interop.py --ktx ktx
```

测试使用独立的 `ktx extract --raw` 逐字节比较图像。工作流用同一工具的 `ktx validate` 检查重打包产物。
