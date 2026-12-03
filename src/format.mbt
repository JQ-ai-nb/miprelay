///|
/// The texel block geometry and WebGPU name for a GPU-ready VkFormat.
pub struct Format {
  vk_format : UInt32
  gpu_format : String
  feature : String?
  block_width : Int32
  block_height : Int32
  bytes_per_block : Int32
  type_size : UInt32
  srgb : Bool
  color_model : Int32
}

///|
fn plain(
  code : UInt32,
  name : String,
  size : Int32,
  type_size : UInt32,
  srgb : Bool,
) -> Format {
  {
    vk_format: code,
    gpu_format: name,
    feature: None,
    block_width: 1,
    block_height: 1,
    bytes_per_block: size,
    type_size,
    srgb,
    color_model: 1,
  }
}

///|
fn blocks(
  code : UInt32,
  name : String,
  family : String,
  size : Int32,
  model : Int32,
  srgb : Bool,
  width~ : Int32 = 4,
  height~ : Int32 = 4,
) -> Format {
  {
    vk_format: code,
    gpu_format: name,
    feature: Some(family),
    block_width: width,
    block_height: height,
    bytes_per_block: size,
    type_size: 1,
    srgb,
    color_model: model,
  }
}

///|
let astc_blocks : FixedArray[(Int32, Int32)] = [
  (4, 4),
  (5, 4),
  (5, 5),
  (6, 5),
  (6, 6),
  (8, 5),
  (8, 6),
  (8, 8),
  (10, 5),
  (10, 6),
  (10, 8),
  (10, 10),
  (12, 10),
  (12, 12),
]

///|
/// GPU-ready formats supported by the reader. BC1 RGB is excluded because
/// WebGPU's BC1 interpretation includes a one-bit alpha channel.
pub fn lookup_format(code : UInt32) -> Format raise TextureError {
  let bc = "texture-compression-bc"
  let etc = "texture-compression-etc2"
  match code {
    9 => plain(code, "r8unorm", 1, 1, false)
    16 => plain(code, "rg8unorm", 2, 1, false)
    37 => plain(code, "rgba8unorm", 4, 1, false)
    43 => plain(code, "rgba8unorm-srgb", 4, 1, true)
    44 => plain(code, "bgra8unorm", 4, 1, false)
    50 => plain(code, "bgra8unorm-srgb", 4, 1, true)
    97 => plain(code, "rgba16float", 8, 2, false)
    133 => blocks(code, "bc1-rgba-unorm", bc, 8, 128, false)
    134 => blocks(code, "bc1-rgba-unorm-srgb", bc, 8, 128, true)
    135 => blocks(code, "bc2-rgba-unorm", bc, 16, 129, false)
    136 => blocks(code, "bc2-rgba-unorm-srgb", bc, 16, 129, true)
    137 => blocks(code, "bc3-rgba-unorm", bc, 16, 130, false)
    138 => blocks(code, "bc3-rgba-unorm-srgb", bc, 16, 130, true)
    139 => blocks(code, "bc4-r-unorm", bc, 8, 131, false)
    140 => blocks(code, "bc4-r-snorm", bc, 8, 131, false)
    141 => blocks(code, "bc5-rg-unorm", bc, 16, 132, false)
    142 => blocks(code, "bc5-rg-snorm", bc, 16, 132, false)
    143 => blocks(code, "bc6h-rgb-ufloat", bc, 16, 133, false)
    144 => blocks(code, "bc6h-rgb-float", bc, 16, 133, false)
    145 => blocks(code, "bc7-rgba-unorm", bc, 16, 134, false)
    146 => blocks(code, "bc7-rgba-unorm-srgb", bc, 16, 134, true)
    147 => blocks(code, "etc2-rgb8unorm", etc, 8, 161, false)
    148 => blocks(code, "etc2-rgb8unorm-srgb", etc, 8, 161, true)
    149 => blocks(code, "etc2-rgb8a1unorm", etc, 8, 161, false)
    150 => blocks(code, "etc2-rgb8a1unorm-srgb", etc, 8, 161, true)
    151 => blocks(code, "etc2-rgba8unorm", etc, 16, 161, false)
    152 => blocks(code, "etc2-rgba8unorm-srgb", etc, 16, 161, true)
    153 => blocks(code, "eac-r11unorm", etc, 8, 161, false)
    154 => blocks(code, "eac-r11snorm", etc, 8, 161, false)
    155 => blocks(code, "eac-rg11unorm", etc, 16, 161, false)
    156 => blocks(code, "eac-rg11snorm", etc, 16, 161, false)
    code if code >= 157 && code <= 184 => {
      let index = (code - 157).reinterpret_as_int()
      let (width, height) = astc_blocks[index / 2]
      let srgb = index % 2 == 1
      let suffix = if srgb { "-srgb" } else { "" }
      blocks(
        code,
        "astc-\{width}x\{height}-unorm\{suffix}",
        "texture-compression-astc",
        16,
        162,
        srgb,
        width~,
        height~,
      )
    }
    _ => raise Unsupported("VkFormat \{code}")
  }
}

///|
fn blocks_across(pixels : Int32, block : Int32) -> Int32 {
  // Equivalent to a ceil division without overflowing at INT_MAX.
  (pixels - 1) / block + 1
}

///|
fn mul_size(left : UInt64, right : UInt64) -> UInt64 raise TextureError {
  if right != 0 && left > 0xffff_ffff_ffff_ffffUL / right {
    raise Limit("texel footprint exceeds 64-bit address space")
  }
  left * right
}

///|
pub struct ImageLayout {
  width : Int32
  height : Int32
  block_rows : Int32
  bytes_per_row : UInt64
  bytes_per_image : UInt64
}

///|
/// Measure one tightly packed 2D image, including partial edge blocks.
pub fn Format::layout(
  self : Format,
  width : Int32,
  height : Int32,
) -> ImageLayout raise TextureError {
  if width <= 0 || height <= 0 {
    raise Invalid("image dimensions must be positive")
  }
  let block_rows = blocks_across(height, self.block_height)
  let bytes_per_row = blocks_across(width, self.block_width).to_uint64() *
    self.bytes_per_block.to_uint64()
  let bytes_per_image = mul_size(bytes_per_row, block_rows.to_uint64())
  { width, height, block_rows, bytes_per_row, bytes_per_image, }
}
