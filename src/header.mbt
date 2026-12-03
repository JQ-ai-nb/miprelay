///|
#derive(Eq, @debug.Debug)
pub(all) enum Supercompression {
  Raw
  Zstd
}

///|
/// Header for the supported 2D texture profile. Faces are ordered +X, -X,
/// +Y, -Y, +Z, -Z. Array layers each contain all faces of that layer.
#derive(@debug.Debug)
pub struct Header {
  vk_format : UInt32
  type_size : UInt32
  width : Int32
  height : Int32
  layers : Int32
  is_array : Bool
  faces : Int32
  levels : Int32
  suggest_mip_generation : Bool
  compression : Supercompression
  dfd : Span
  kvd : Span
  prelude_size : Int32
}

///|
fn mip_capacity(width : Int32, height : Int32) -> Int32 {
  let mut size = @cmp.maximum(width, height)
  let mut count = 0
  while size > 0 {
    size = size >> 1
    count += 1
  }
  count
}

///|
/// Inspect the fixed 80-byte header of a KTX2 resource. The caller supplies
/// the total source length, which can exceed the address space of a byte array.
/// On success, prelude_size gives the bounded prefix length needed to open it.
pub fn read_header(
  prefix : BytesView,
  file_size : UInt64,
  metadata_limit~ : Int32 = 256 * 1024,
) -> Header raise TextureError {
  if prefix.length() < header_size || file_size < header_size.to_uint64() {
    raise Truncated("KTX2 header")
  }
  if prefix[:12] != identifier[:] {
    raise Invalid("KTX2 identifier")
  }
  let width = int_field(u32(prefix, 20), "pixelWidth")
  let height = int_field(u32(prefix, 24), "pixelHeight")
  if width == 0 {
    raise Invalid("zero pixelWidth")
  }
  if height == 0 || u32(prefix, 28) != 0 {
    raise Unsupported("only 2D textures, arrays and cubemaps are supported")
  }
  let is_array = u32(prefix, 32) != 0
  let layers = @cmp.maximum(1, int_field(u32(prefix, 32), "layerCount"))
  let faces = match u32(prefix, 36) {
    1 => 1
    6 if width == height => 6
    _ => raise Invalid("face count or cubemap dimensions")
  }
  let declared_levels = int_field(u32(prefix, 40), "levelCount")
  let levels = @cmp.maximum(1, declared_levels)
  if levels > mip_capacity(width, height) {
    raise Invalid("levelCount exceeds the mip pyramid")
  }
  let compression = match u32(prefix, 44) {
    0 => Raw
    2 => Zstd
    code => raise Unsupported("supercompression scheme \{code}")
  }
  if u64(prefix, 64) != 0 || u64(prefix, 72) != 0 {
    raise Invalid("unexpected supercompression global data")
  }
  let dfd = {
    offset: u32(prefix, 48).to_uint64(),
    length: u32(prefix, 52).to_uint64(),
  }
  let kvd = {
    offset: u32(prefix, 56).to_uint64(),
    length: u32(prefix, 60).to_uint64(),
  }
  let index_end = (header_size + 24 * levels).to_uint64()
  if dfd.offset != index_end || dfd.length < 28 || dfd.length % 4 != 0 {
    raise Invalid("data format descriptor position or size")
  }
  dfd.check(file_size, "data format descriptor")
  let prelude_end = if kvd.length == 0 {
    if kvd.offset != 0 {
      raise Invalid("nonzero offset for absent key/value data")
    }
    dfd.end()
  } else {
    if kvd.offset != dfd.end() || kvd.length % 4 != 0 {
      raise Invalid("key/value data position or size")
    }
    kvd.check(file_size, "key/value data")
    kvd.end()
  }
  if metadata_limit < 0 || prelude_end > metadata_limit.to_uint64() {
    raise Limit("texture metadata exceeds prefix budget")
  }
  {
    vk_format: u32(prefix, 12),
    type_size: u32(prefix, 16),
    width,
    height,
    layers,
    is_array,
    faces,
    levels,
    suggest_mip_generation: declared_levels == 0,
    compression,
    dfd,
    kvd,
    prelude_size: prelude_end.to_int(),
  }
}

///|
pub extend Supercompression with Eq::{equal, not_equal}

///|
pub extend Supercompression with @debug.Debug::{to_repr}

///|
pub extend Header with @debug.Debug::{to_repr}
