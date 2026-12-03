///|
pub struct GpuTexture {
  format : String
  width : Int32
  height : Int32
  mip_levels : Int32
  array_layers : Int32
  view_dimension : String
}

///|
pub struct GpuCopy {
  width : Int32
  height : Int32
  mip : Int32
  array_layer : Int32
  bytes_per_row : UInt64
  rows_per_image : Int32
  source : Span
}

///|
/// Describe a WebGPU 2D texture after checking the chosen device limits and
/// explicitly enabled compression features. Color, swizzle and orientation
/// metadata remain available for the renderer to interpret.
pub fn Texture::webgpu_texture(
  self : Texture,
  features : ArrayView[String],
  max_dimension_2d : Int32,
  max_array_layers : Int32,
) -> GpuTexture raise TextureError {
  let { width, height, layers, faces, is_array, levels, .. } = self.header
  if width > max_dimension_2d ||
    height > max_dimension_2d ||
    max_array_layers < 1 ||
    layers > max_array_layers / faces {
    raise Limit("texture exceeds WebGPU device dimensions or array layers")
  }
  let format = self.format
  if format.feature is Some(feature) {
    if !features.contains(feature) {
      raise Unsupported("WebGPU device feature \{feature} is required")
    }
    if width % format.block_width != 0 || height % format.block_height != 0 {
      raise Unsupported("WebGPU base dimensions must align to the texel block")
    }
  }
  let view_dimension = match (faces, is_array) {
    (6, true) => "cube-array"
    (6, false) => "cube"
    (_, true) => "2d-array"
    (_, false) => "2d"
  }
  {
    format: format.gpu_format,
    width,
    height,
    mip_levels: levels,
    array_layers: layers * faces,
    view_dimension,
  }
}

///|
/// Give the layout for GPUQueue.writeTexture for one layer or face. Copy
/// extents use physical block-aligned mip sizes. The source range is relative
/// to the level after container supercompression has been removed.
pub fn Texture::webgpu_copy(
  self : Texture,
  mip : Int32,
  layer : Int32,
  face : Int32,
) -> GpuCopy raise TextureError {
  let source = self.image_in_level(mip, layer, face)
  let image = self.level(mip).image
  let format = self.format
  let width_blocks = blocks_across(image.width, format.block_width)
  if width_blocks > 0x7fff_ffff / format.block_width ||
    image.block_rows > 0x7fff_ffff / format.block_height ||
    layer > (0x7fff_ffff - face) / self.header.faces {
    raise Limit("WebGPU copy layout exceeds addressable dimensions")
  }
  {
    width: width_blocks * format.block_width,
    height: image.block_rows * format.block_height,
    mip,
    array_layer: layer * self.header.faces + face,
    bytes_per_row: image.bytes_per_row,
    rows_per_image: image.block_rows,
    source,
  }
}
