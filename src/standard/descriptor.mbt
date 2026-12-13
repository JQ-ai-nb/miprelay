///|
/// Basic Data Format Descriptor. Each block dimension is the decoded dimension
/// of a texel block. Plane sizes can be zero in older supercompressed files.
#derive(@debug.Debug)
pub struct Descriptor {
  version : UInt32
  color_model : UInt32
  color_primaries : UInt32
  transfer_function : UInt32
  flags : UInt32
  block_width : UInt32
  block_height : UInt32
  block_depth : UInt32
  block_fourth : UInt32
  sample_count : Int32
  plane_sizes : Bytes
  priv sample_data : Bytes
}

///|
pub extend Descriptor with @debug.Debug::{to_repr}

///|
fn read_descriptor(
  bytes : BytesView,
  header : Header,
) -> Descriptor raise ContainerError {
  if u32(bytes, 0).to_uint64() != bytes.length().to_uint64() ||
    u32(bytes, 4) != 0 {
    raise Invalid("invalid basic data format descriptor")
  }
  let word = u32(bytes, 8)
  let version = word & 0xffff
  let size = (word >> 16).reinterpret_as_int()
  if size < 24 || size > bytes.length() - 4 || (size - 24) % 16 != 0 {
    raise Invalid("malformed basic data format descriptor")
  }
  if version != 2 {
    raise Unsupported("basic data format descriptor version \{version}")
  }
  let descriptor = {
    version,
    color_model: bytes[12].to_uint(),
    color_primaries: bytes[13].to_uint(),
    transfer_function: bytes[14].to_uint(),
    flags: bytes[15].to_uint(),
    block_width: bytes[16].to_uint() + 1,
    block_height: bytes[17].to_uint() + 1,
    block_depth: bytes[18].to_uint() + 1,
    block_fourth: bytes[19].to_uint() + 1,
    sample_count: (size - 24) / 16,
    plane_sizes: bytes[20:28].to_owned(),
    sample_data: bytes[28:4 + size].to_owned(),
  }
  let block_compressed = descriptor.color_model >= 128
  if block_compressed &&
    (
      header.height == 0 ||
      header.type_size != 1 ||
      header.declared_level_count == 0
    ) {
    raise Invalid("invalid block-compressed texture shape or typeSize")
  }
  if descriptor.block_depth > 1 && header.depth == 0 {
    raise Invalid("a 3D texel block requires a 3D texture")
  }
  if is_pvrtc(header.vk_format) {
    let expected_model = if is_pvrtc1(header.vk_format) { 164U } else { 165U }
    let expected_width = if (header.vk_format & 1U) == 0 { 8U } else { 4U }
    // KTX 2.0, Dimensions. This constraint applies to logical image sizes,
    // independently of the minimum physical footprint of two words per axis.
    if is_pvrtc1(header.vk_format) &&
      (
        header.height == 0 ||
        (header.width & (header.width - 1U)) != 0 ||
        (header.height & (header.height - 1U)) != 0
      ) {
      raise Invalid("PVRTC1 width and height must be powers of two")
    }
    if descriptor.color_model != expected_model ||
      descriptor.block_width != expected_width ||
      descriptor.block_height != 4 ||
      descriptor.block_depth != 1 ||
      descriptor.block_fourth != 1 ||
      (
        descriptor.plane_sizes != b"\x08\x00\x00\x00\x00\x00\x00\x00" &&
        !(header.scheme != 0 &&
        descriptor.plane_sizes == b"\x00\x00\x00\x00\x00\x00\x00\x00")
      ) {
      raise Invalid("PVRTC descriptor disagrees with its VkFormat")
    }
  }
  if descriptor.color_model == 163 || header.scheme == 1 {
    if descriptor.color_model != 163 ||
      header.scheme != 1 ||
      descriptor.block_width != 4 ||
      descriptor.block_height != 4 ||
      descriptor.block_depth != 1 ||
      descriptor.block_fourth != 1 ||
      (descriptor.sample_count != 1 && descriptor.sample_count != 2) {
      raise Invalid("BasisLZ requires an ETC1S basic descriptor")
    }
    let planes = descriptor.plane_sizes
    if planes != b"\x00\x00\x00\x00\x00\x00\x00\x00" {
      let alpha = if descriptor.sample_count == 2 { b"\x08" } else { b"\x00" }
      if planes[0] != 8 ||
        planes[1] != alpha[0] ||
        planes[2:] != b"\x00\x00\x00\x00\x00\x00"[:] {
        raise Invalid("invalid ETC1S plane sizes")
      }
    }
  }
  if descriptor.color_model == 166 {
    if header.vk_format != 0 ||
      header.scheme == 1 ||
      descriptor.block_width != 4 ||
      descriptor.block_height != 4 ||
      descriptor.block_depth != 1 ||
      descriptor.block_fourth != 1 ||
      descriptor.sample_count != 1 ||
      (
        descriptor.plane_sizes != b"\x10\x00\x00\x00\x00\x00\x00\x00" &&
        !(header.scheme != 0 &&
        descriptor.plane_sizes == b"\x00\x00\x00\x00\x00\x00\x00\x00")
      ) {
      raise Invalid("invalid UASTC basic descriptor")
    }
  }
  let mut at = size + 4
  while at < bytes.length() {
    if bytes.length() - at < 8 {
      raise Invalid("incomplete extra data format descriptor")
    }
    let kind = u32(bytes, at)
    let span = (u32(bytes, at + 4) >> 16).reinterpret_as_int()
    if kind == 0 || span < 8 || span % 4 != 0 || span > bytes.length() - at {
      raise Invalid("invalid extra data format descriptor")
    }
    at += span
  }
  descriptor
}

///|
fn is_pvrtc(vk_format : UInt32) -> Bool {
  vk_format >= 1000054000 && vk_format <= 1000054007
}

///|
fn is_pvrtc1(vk_format : UInt32) -> Bool {
  match vk_format {
    1000054000 | 1000054001 | 1000054004 | 1000054005 => true
    _ => false
  }
}

///|
fn dfd_texel_size(descriptor : Descriptor, vk_format : UInt32) -> UInt64 {
  // KTX2 section 3.13.2 adds padding to these packed depth/stencil formats.
  match vk_format {
    128 => 4UL
    130 => 8UL
    code if is_pvrtc(code) => 8UL
    _ => {
      let mut size = 0UL
      for i in 0..<8 {
        size += descriptor.plane_sizes[i].to_uint().to_uint64()
      }
      size
    }
  }
}

///|
fn block_alignment(bytes_per_block : UInt64) -> UInt64 {
  if bytes_per_block % 4 == 0 {
    bytes_per_block
  } else if bytes_per_block % 2 == 0 {
    bytes_per_block * 2
  } else {
    bytes_per_block * 4
  }
}

///|
/// A basic DFD sample. The storage qualifiers are the high four bits of the
/// channel byte, shifted down. Lower and upper retain their original bit patterns.
#derive(@debug.Debug)
pub struct Sample {
  bit_offset : UInt32
  bit_length : UInt32
  channel_type : UInt32
  qualifiers : UInt32
  positions : Bytes
  lower : UInt32
  upper : UInt32
}

///|
pub extend Sample with @debug.Debug::{to_repr}

///|
pub fn Descriptor::sample(
  self : Descriptor,
  index : Int32,
) -> Sample raise ContainerError {
  if index < 0 || index >= self.sample_count {
    raise Invalid("DFD sample index out of range")
  }
  let bytes = self.sample_data[:]
  let at = index * 16
  let channel = bytes[at + 3].to_uint()
  {
    bit_offset: u32(bytes, at) & 0xffff,
    bit_length: bytes[at + 2].to_uint() + 1,
    channel_type: channel & 0x0f,
    qualifiers: channel >> 4,
    positions: bytes[at + 4:at + 8].to_owned(),
    lower: u32(bytes, at + 8),
    upper: u32(bytes, at + 12),
  }
}
