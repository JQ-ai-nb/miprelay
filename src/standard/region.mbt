///|
/// A nonempty rectangle in the selected mip's stored texel coordinates.
/// The right and bottom boundaries are exclusive. KTXorientation metadata
/// does not transform these coordinates.
pub(all) struct TexelRect {
  x : UInt32
  y : UInt32
  width : UInt32
  height : UInt32
}

///|
/// Concatenating requests in order yields tightly packed rows of pixel or
/// compressed block data. Each entry is an absolute byte range in the file.
pub struct RegionReadPlan {
  requests : Array[Span]
  row_bytes : UInt64
  block_rows : UInt64
  output_bytes : UInt64
}

///|
/// Block layout for formats with independently addressable, row-major blocks.
/// Unknown vendor layouts and PVRTC do not have this guarantee. The logical
/// size of each row includes any final partial block at the image boundary.
fn Container::region_block_bytes(
  self : Container,
) -> UInt64 raise ContainerError {
  let d = self.descriptor
  if self.header.scheme == 1 {
    raise Unsupported("BasisLZ requires transcoding before region extraction")
  }
  if d.block_depth != 1 ||
    d.block_fourth != 1 ||
    d.plane_sizes[1:] != b"\x00\x00\x00\x00\x00\x00\x00"[:] {
    raise Unsupported("region reads require a single plane of 2D blocks")
  }
  let vk = self.header.vk_format
  let n = dfd_texel_size(d, vk)
  if n == 0 {
    raise Unsupported("an addressable block needs a nonzero storage size")
  }
  if vk >= 1 && vk <= 130 {
    if d.block_width != 1 || d.block_height != 1 || d.color_model >= 128 {
      raise Invalid("packed texel format has a non-texel descriptor")
    }
  } else if vk >= 131 && vk <= 156 {
    // BC1..BC7 and ETC2/EAC. All use 4x4 blocks of either 8 or 16 bytes.
    let short = vk <= 134 ||
      (vk >= 139 && vk <= 140) ||
      (vk >= 147 && vk <= 150) ||
      (vk >= 153 && vk <= 154)
    let model = if vk <= 134 {
      128U
    } else if vk <= 146 {
      129U + (vk - 135) / 2
    } else {
      161U
    }
    if d.color_model != model ||
      d.block_width != 4 ||
      d.block_height != 4 ||
      n != (if short { 8UL } else { 16UL }) {
      raise Invalid("descriptor disagrees with the BC/ETC block footprint")
    }
  } else if @vkblocks.astc_ldr_footprint(vk) is Some((w, h)) {
    if d.color_model != 162 ||
      d.block_width != w.reinterpret_as_uint() ||
      d.block_height != h.reinterpret_as_uint() ||
      n != 16 {
      raise Invalid("descriptor disagrees with the ASTC block footprint")
    }
  } else if vk == 0 && d.color_model == 166 {
    if d.block_width != 4 || d.block_height != 4 || n != 16 {
      raise Invalid("descriptor disagrees with the UASTC block footprint")
    }
  } else {
    raise Unsupported("unrecognized row-addressable format for region reads")
  }
  n
}

///|
fn region_axis(
  start : UInt32,
  size : UInt32,
  extent : UInt32,
  block : UInt32,
) -> (UInt64, UInt64) raise ContainerError {
  if size == 0 || start >= extent || size > extent - start {
    raise Invalid("region is empty or outside the mip extent")
  }
  // Only the last stored block may extend past the logical image edge.
  if start % block != 0 || (size % block != 0 && size != extent - start) {
    raise Invalid("region boundaries must align to blocks or the mip edge")
  }
  ((start / block).to_uint64(), block_count(size, block))
}

///|
/// Description of a tile in the *decoded* mip, including its array, face and
/// depth offset. The first byte is relative to the start of the decoded mip.
/// row_stride includes unselected columns. row_bytes counts selected blocks.
pub struct RegionLayout {
  first : UInt64
  row_stride : UInt64
  row_bytes : UInt64
  block_rows : UInt64
  block_bytes : UInt64
  output_bytes : UInt64
}

///|
/// Map texel coordinates to decoded byte ranges using the metadata alone.
/// For Zstd and ZLIB these offsets are valid after inflating the entire mip.
/// The result includes complete final blocks even on a partial image edge.
pub fn Container::region_layout(
  self : Container,
  key : SubresourceKey,
  rect : TexelRect,
) -> RegionLayout raise ContainerError {
  let block = self.region_block_bytes()
  let mip = self.level(key.mip)
  let slice = self.subresource_span(
    key.mip,
    key.layer,
    key.face,
    key.depth_block,
  )
  let (x, cols) = region_axis(
    rect.x,
    rect.width,
    mip.width,
    self.descriptor.block_width,
  )
  let (y, rows) = region_axis(
    rect.y,
    rect.height,
    mip.height,
    self.descriptor.block_height,
  )
  let stride = checked_multiply(
    block_count(mip.width, self.descriptor.block_width),
    block,
  )
  let row_bytes = checked_multiply(cols, block)
  let output_bytes = checked_multiply(row_bytes, rows)
  // read_levels checks packed size for nonzero 2D blocks. Both products
  // and the last byte of the tile are bounded by the selected slice.
  {
    first: slice.offset + stride * y + x * block,
    row_stride: stride,
    row_bytes,
    block_rows: rows,
    block_bytes: block,
    output_bytes,
  }
}

///|
/// Number and size of contiguous runs before any transport-specific splitting.
/// A full-width tile can be copied with one read, even for very tall mipmaps.
pub fn RegionLayout::runs(self : RegionLayout) -> (UInt64, UInt64) {
  if self.row_stride == self.row_bytes {
    (1UL, self.output_bytes)
  } else {
    (self.block_rows, self.row_bytes)
  }
}

///|
/// Plan exact reads for a tile in one image without loading the mip. Width and
/// height count texels, even for block formats. Origins must align to blocks,
/// and the far edge may end inside a block only at the edge of the mip.
/// A cap smaller than one stored block is refused. Full-width rows coalesce;
/// partial rows never read unselected blocks or alignment padding.
/// The plan contains at most 65,536 requests regardless of caller limits.
pub fn Container::plan_raw_region(
  self : Container,
  key : SubresourceKey,
  rect : TexelRect,
  max_output_bytes~ : UInt64 = 64UL * 1024 * 1024,
  max_request_bytes~ : UInt64 = 8UL * 1024 * 1024,
  max_requests~ : Int32 = 65_536,
) -> RegionReadPlan raise ContainerError {
  if max_requests < 1 || max_request_bytes == 0 || max_output_bytes == 0 {
    raise Invalid("region budgets must be positive")
  }
  if self.header.scheme != 0 {
    raise Unsupported("region reads require a mip without supercompression")
  }
  let layout = self.region_layout(key, rect)
  let output_bytes = layout.output_bytes
  if output_bytes > max_output_bytes {
    raise Limit("region output exceeds max_output_bytes")
  }
  let chunk = max_request_bytes - max_request_bytes % layout.block_bytes
  if chunk == 0 {
    raise Limit("a single block exceeds max_request_bytes")
  }
  let (runs, run_bytes) = layout.runs()
  let count = checked_multiply(runs, 1 + (run_bytes - 1) / chunk)
  if count > @cmp.minimum(max_requests, 65_536).to_uint64() {
    raise Limit("region needs too many requests")
  }
  let first = self.levels[key.mip].span.offset + layout.first
  let requests : Array[Span] = []
  for i in 0..<runs.to_int() {
    let at = first + i.to_uint64() * layout.row_stride
    let mut offset = 0UL
    while offset < run_bytes {
      let length = @cmp.minimum(chunk, run_bytes - offset)
      requests.push({ offset: at + offset, length, })
      offset += length
    }
  }
  {
    requests,
    row_bytes: layout.row_bytes,
    block_rows: layout.block_rows,
    output_bytes,
  }
}
