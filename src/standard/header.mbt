///|
let header_size : Int32 = 80

///|
let identifier : Bytes = b"\xABKTX 20\xBB\r\n\x1A\n"

///|
/// Errors produced by the KTX2 container reader.
#derive(@debug.Debug)
pub suberror ContainerError {
  Invalid(String)
  Truncated(String)
  Unsupported(String)
  Limit(String)
}

///|
pub extend ContainerError with @debug.Debug::{to_repr}

///|
/// A byte range, normally relative to the beginning of the source file.
#derive(Eq, @debug.Debug)
pub(all) struct Span {
  offset : UInt64
  length : UInt64
}

///|
pub extend Span with Eq::{equal, not_equal}

///|
pub extend Span with @debug.Debug::{to_repr}

///|
fn Span::check(
  self : Span,
  length : UInt64,
  section : String,
) -> Unit raise ContainerError {
  if self.offset > length || self.length > length - self.offset {
    raise Truncated(section)
  }
}

///|
fn Span::end(self : Span) -> UInt64 {
  self.offset + self.length
}

///|
fn u32(bytes : BytesView, at : Int32) -> UInt32 {
  bytes[at].to_uint() |
  (bytes[at + 1].to_uint() << 8) |
  (bytes[at + 2].to_uint() << 16) |
  (bytes[at + 3].to_uint() << 24)
}

///|
fn u64(bytes : BytesView, at : Int32) -> UInt64 {
  u32(bytes, at).to_uint64() | (u32(bytes, at + 4).to_uint64() << 32)
}

///|
fn prefix_view(bytes : BytesView, span : Span) -> BytesView {
  bytes[span.offset.to_int():span.end().to_int()]
}

///|
fn padding(offset : UInt64, alignment : UInt64) -> UInt64 {
  (alignment - offset % alignment) % alignment
}

///|
fn check_zero_padding(
  bytes : BytesView,
  start : UInt64,
  stop : UInt64,
) -> Unit raise ContainerError {
  // When the caller supplies only the metadata prefix, the actual mip padding
  // is the responsibility of the range transport.
  let stop = @cmp.minimum(stop, bytes.length().to_uint64()).to_int()
  if start < stop.to_uint64() {
    for i in start.to_int()..<stop {
      if bytes[i] != 0 {
        raise Invalid("nonzero KTX2 section padding")
      }
    }
  }
}

///|
fn checked_multiply(
  left : UInt64,
  right : UInt64,
) -> UInt64 raise ContainerError {
  if right != 0 && left > 0xffff_ffff_ffff_ffffUL / right {
    raise Limit("KTX2 layout cannot fit a 64-bit size")
  }
  left * right
}

///|
/// The on-disk KTX2 header and index section ranges.
#derive(@debug.Debug)
pub struct Header {
  vk_format : UInt32
  type_size : UInt32
  width : UInt32
  height : UInt32
  depth : UInt32
  layer_count : UInt32
  face_count : UInt32
  declared_level_count : UInt32
  scheme : UInt32
  levels : Int32
  prelude_size : Int32
  dfd : Span
  kvd : Span
  sgd : Span
}

///|
pub extend Header with @debug.Debug::{to_repr}

///|
/// Effective number of layers, with the non-array sentinel treated as one.
pub fn Header::layers(self : Header) -> UInt32 {
  @cmp.maximum(self.layer_count, 1U)
}

///|
fn mip_capacity(width : UInt32, height : UInt32, depth : UInt32) -> Int32 {
  let mut side = @cmp.maximum(width, @cmp.maximum(height, depth))
  let mut count = 0
  while side > 0 {
    side = side >> 1
    count += 1
  }
  count
}

///|
fn prohibited_format(format : UInt32) -> Bool {
  // Known prohibited values in KTX 2.0.4 table 1.
  match format {
    11
    | 12
    | 18
    | 19
    | 25
    | 26
    | 32
    | 33
    | 39
    | 40
    | 46
    | 47
    | 53
    | 54
    | 60
    | 61
    | 66
    | 67
    | 72
    | 73
    | 79
    | 80
    | 86
    | 87
    | 93
    | 94
    | 1000156002
    | 1000156003
    | 1000156004
    | 1000156005
    | 1000156006
    | 1000156012
    | 1000156013
    | 1000156014
    | 1000156015
    | 1000156016
    | 1000156022
    | 1000156023
    | 1000156024
    | 1000156025
    | 1000156026
    | 1000156029
    | 1000156030
    | 1000156031
    | 1000156032
    | 1000156033
    | 1000330000
    | 1000330001
    | 1000330002
    | 1000330003 => true
    _ => false
  }
}

///|
/// Inspect the fixed KTX2 header without downloading the level index or payload.
/// The returned prelude size includes the index, DFD, KVD and, when present, SGD.
pub fn read_header(
  prefix : BytesView,
  file_size : UInt64,
  metadata_limit~ : Int32 = 16 * 1024 * 1024,
) -> Header raise ContainerError {
  if prefix.length() < header_size || file_size < header_size.to_uint64() {
    raise Truncated("KTX2 header")
  }
  if prefix[:12] != identifier[:] {
    raise Invalid("KTX2 identifier")
  }
  let vk_format = u32(prefix, 12)
  let type_size = u32(prefix, 16)
  if prohibited_format(vk_format) {
    raise Invalid("VkFormat is prohibited in KTX2")
  }
  if type_size != 1 && type_size != 2 && type_size != 4 && type_size != 8 {
    raise Invalid("invalid KTX2 typeSize")
  }
  if vk_format == 0 && type_size != 1 {
    raise Invalid("VK_FORMAT_UNDEFINED requires typeSize 1")
  }
  let width = u32(prefix, 20)
  let height = u32(prefix, 24)
  let depth = u32(prefix, 28)
  let layer_count = u32(prefix, 32)
  let face_count = u32(prefix, 36)
  if width == 0 || (height == 0 && depth != 0) {
    raise Invalid("invalid KTX2 dimensions")
  }
  if face_count != 1 && (face_count != 6 || width != height || depth != 0) {
    raise Invalid("invalid KTX2 face count or cubemap shape")
  }
  if depth != 0 && vk_format >= 124 && vk_format <= 130 {
    raise Invalid("depth/stencil textures cannot be 3D")
  }
  let declared_level_count = u32(prefix, 40)
  let max_levels = mip_capacity(width, height, depth)
  if declared_level_count > max_levels.reinterpret_as_uint() {
    raise Invalid("level count exceeds mip pyramid")
  }
  let levels = @cmp.maximum(1, declared_level_count.reinterpret_as_int())
  let scheme = u32(prefix, 44)
  if scheme > 3 {
    raise Unsupported("unrecognized supercompression scheme \{scheme}")
  }
  if scheme == 1 && vk_format != 0 {
    raise Invalid("BasisLZ requires VK_FORMAT_UNDEFINED")
  }
  let dfd = {
    offset: u32(prefix, 48).to_uint64(),
    length: u32(prefix, 52).to_uint64(),
  }
  let kvd = {
    offset: u32(prefix, 56).to_uint64(),
    length: u32(prefix, 60).to_uint64(),
  }
  let sgd = { offset: u64(prefix, 64), length: u64(prefix, 72), }
  let index_end = (header_size + 24 * levels).to_uint64()
  if dfd.offset != index_end || dfd.length < 28 || dfd.length % 4 != 0 {
    raise Invalid("invalid data format descriptor position or size")
  }
  dfd.check(file_size, "data format descriptor")
  let kvd_end = if kvd.length == 0 {
    if kvd.offset != 0 {
      raise Invalid("nonzero offset for absent KVD")
    }
    dfd.end()
  } else {
    if kvd.offset != dfd.end() || kvd.length % 4 != 0 {
      raise Invalid("invalid KVD position or size")
    }
    kvd.check(file_size, "key/value data")
    kvd.end()
  }
  let prelude_end = if scheme == 1 {
    if sgd.length < 20 ||
      sgd.offset < kvd_end ||
      sgd.offset - kvd_end != padding(kvd_end, 8) {
      raise Invalid("invalid BasisLZ global data position or size")
    }
    sgd.check(file_size, "supercompression global data")
    sgd.end()
  } else {
    if sgd.offset != 0 || sgd.length != 0 {
      raise Invalid("unexpected supercompression global data")
    }
    kvd_end
  }
  if metadata_limit < 0 || prelude_end > metadata_limit.to_uint64() {
    raise Limit("KTX2 metadata exceeds prefix budget")
  }
  {
    vk_format,
    type_size,
    width,
    height,
    depth,
    layer_count,
    face_count,
    declared_level_count,
    scheme,
    levels,
    prelude_size: prelude_end.to_int(),
    dfd,
    kvd,
    sgd,
  }
}
