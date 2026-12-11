///|
/// Indexed mip with normalized dimensions. An absent height or depth is one.
#derive(@debug.Debug)
pub struct Level {
  mip : Int32
  span : Span
  decoded_bytes : UInt64
  width : UInt32
  height : UInt32
  depth : UInt32
}

///|
pub extend Level with @debug.Debug::{to_repr}

///|
/// A streaming KTX2 container manifest. It verifies structure and leaves
/// decompression, pixel interpretation and upload to the consumer.
pub struct Container {
  header : Header
  descriptor : Descriptor
  file_size : UInt64
  level_alignment : UInt64
  basis_global : BasisGlobal?
  priv levels : Array[Level]
  priv entries : Map[String, Bytes]
}

///|
fn mip_side(size : UInt32, mip : Int32) -> UInt32 {
  @cmp.maximum(1U, size >> mip)
}

///|
fn block_count(size : UInt32, block : UInt32) -> UInt64 {
  ((size - 1) / block + 1).to_uint64()
}

///|
fn packed_size(
  level : Level,
  descriptor : Descriptor,
  images : UInt64,
  bytes_per_block : UInt64,
  min_blocks_xy : UInt64,
) -> UInt64 raise ContainerError {
  let blocks_x = @cmp.maximum(
    min_blocks_xy,
    block_count(level.width, descriptor.block_width),
  )
  let blocks_y = @cmp.maximum(
    min_blocks_xy,
    block_count(level.height, descriptor.block_height),
  )
  let blocks_z = block_count(level.depth, descriptor.block_depth)
  let xy = checked_multiply(blocks_x, blocks_y)
  let xyz = checked_multiply(xy, blocks_z)
  checked_multiply(checked_multiply(xyz, images), bytes_per_block)
}

///|
fn read_levels(
  prefix : BytesView,
  header : Header,
  descriptor : Descriptor,
  file_size : UInt64,
  alignment : UInt64,
  block_size : UInt64,
) -> Array[Level] raise ContainerError {
  let images = header.layers().to_uint64() * header.face_count.to_uint64()
  // KDF 1.4 chapter 24: PVRTC1 requires at least two 64-bit words
  // on each axis, even for a 1x1 mip. PVRTC2 has no such minimum.
  let min_blocks_xy = if is_pvrtc1(header.vk_format) { 2UL } else { 1UL }
  let levels = Array::makei(header.levels, mip => {
    let at = header_size + 24 * mip
    let span = { offset: u64(prefix, at), length: u64(prefix, at + 8), }
    span.check(file_size, "mip \{mip}")
    if span.length == 0 {
      raise Invalid("empty mip \{mip}")
    }
    let decoded_bytes = u64(prefix, at + 16)
    let level = {
      mip,
      span,
      decoded_bytes,
      width: mip_side(header.width, mip),
      height: mip_side(header.height, mip),
      depth: mip_side(header.depth, mip),
    }
    if header.scheme == 1 {
      if decoded_bytes != 0 {
        raise Invalid("BasisLZ mip inflated size must be zero")
      }
    } else if decoded_bytes == 0 ||
      decoded_bytes % images != 0 ||
      (header.scheme == 0 && decoded_bytes != span.length) {
      raise Invalid("invalid mip \{mip} sizes")
    } else if block_size > 0 &&
      descriptor.block_fourth == 1 &&
      decoded_bytes !=
      packed_size(level, descriptor, images, block_size, min_blocks_xy) {
      raise Invalid("mip \{mip} size disagrees with its descriptor")
    }
    level
  })
  let mut end = header.prelude_size.to_uint64()
  for mip = levels.length() - 1; mip >= 0; mip = mip - 1 {
    let span = levels[mip].span
    if span.offset < end || span.offset - end != padding(end, alignment) {
      raise Invalid("misordered, overlapping or unaligned mip \{mip}")
    }
    check_zero_padding(prefix, end, span.offset)
    end = span.end()
  }
  if end != file_size {
    raise Invalid("trailing bytes after base level")
  }
  levels
}

///|
/// Read just the metadata prefix. The level payload can remain in a file or
/// at a remote source. Supplying the complete file also checks mip padding.
pub fn open_prefix(
  prefix : BytesView,
  file_size : UInt64,
  metadata_limit~ : Int32 = 16 * 1024 * 1024,
) -> Container raise ContainerError {
  let header = read_header(prefix, file_size, metadata_limit~)
  if prefix.length() < header.prelude_size {
    raise Truncated("KTX2 metadata prefix")
  }
  let descriptor = read_descriptor(prefix_view(prefix, header.dfd), header)
  let entries = read_metadata(prefix_view(prefix, header.kvd))
  validate_metadata(header, entries)
  let bytes_per_block = dfd_texel_size(descriptor, header.vk_format)
  let level_alignment = if header.scheme == 0 {
    if bytes_per_block == 0 {
      raise Invalid("raw texel blocks have no declared size")
    }
    block_alignment(bytes_per_block)
  } else {
    1UL
  }
  let levels = read_levels(
    prefix, header, descriptor, file_size, level_alignment, bytes_per_block,
  )
  let basis_global = if header.scheme == 1 {
    let after_kvd = if header.kvd.length == 0 {
      header.dfd.end()
    } else {
      header.kvd.end()
    }
    check_zero_padding(prefix, after_kvd, header.sgd.offset)
    Some(
      read_basis_global(
        prefix_view(prefix, header.sgd),
        header,
        descriptor,
        levels,
        entries.contains("KTXanimData"),
      ),
    )
  } else {
    None
  }
  {
    header,
    descriptor,
    file_size,
    level_alignment,
    basis_global,
    levels,
    entries,
  }
}

///|
pub fn open_bytes(
  bytes : BytesView,
  metadata_limit~ : Int32 = 16 * 1024 * 1024,
) -> Container raise ContainerError {
  open_prefix(bytes, bytes.length().to_uint64(), metadata_limit~)
}

///|
pub fn Container::metadata(self : Container, key : String) -> Bytes? {
  self.entries.get(key)
}

///|
/// Access logical mip indices from the largest base level at 0 to the smallest.
pub fn Container::level(
  self : Container,
  mip : Int32,
) -> Level raise ContainerError {
  guard self.levels.get(mip) is Some(level) else {
    raise Invalid("mip index out of range")
  }
  level
}

///|
/// Return a layer, face and block-depth slice range in decoded level bytes.
/// BasisLZ slices instead use the offsets in BasisGlobal.
pub fn Container::subresource_span(
  self : Container,
  mip : Int32,
  layer : UInt32,
  face : UInt32,
  depth_block : UInt32,
) -> Span raise ContainerError {
  let level = self.level(mip)
  let slices = block_count(level.depth, self.descriptor.block_depth)
  if self.descriptor.block_fourth != 1 {
    raise Unsupported("cannot split a 4D texel block into depth slices")
  }
  if self.header.scheme == 1 {
    raise Unsupported("BasisLZ slices use the global image descriptor table")
  }
  if layer >= self.header.layers() ||
    face >= self.header.face_count ||
    depth_block.to_uint64() >= slices {
    raise Invalid("KTX2 subresource index out of range")
  }
  let faces = self.header.face_count.to_uint64()
  let images = self.header.layers().to_uint64() * faces
  let subresources = checked_multiply(images, slices)
  if level.decoded_bytes % subresources != 0 {
    raise Unsupported("descriptor does not define equal-sized depth slices")
  }
  let size = level.decoded_bytes / subresources
  let ordinal = (layer.to_uint64() * faces + face.to_uint64()) * slices +
    depth_block.to_uint64()
  { offset: ordinal * size, length: size, }
}
