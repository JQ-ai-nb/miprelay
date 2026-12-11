///|
/// Buffer layout for WebGPU command-encoder texture copies at offset zero.
/// The row and image counts use texel blocks for GPU-compressed formats.
pub struct StagingLayout {
  bytes_per_row : Int32
  rows_per_image : Int32
  images : Int32
  tight_row_bytes : Int32
  tight_bytes : Int32
  required_bytes : Int32
  buffer_bytes : Int32
}

///|
/// Compute the row alignment required by copyBufferToTexture and
/// copyTextureToBuffer. Only the last row may omit its trailing padding.
/// The returned allocation size is rounded up to four bytes so it can be
/// mapped at creation. The budget applies to that actual allocation.
pub fn Format::staging_layout(
  self : Format,
  width : Int32,
  height : Int32,
  images~ : Int32 = 1,
  byte_limit~ : Int32 = 64 * 1024 * 1024,
) -> StagingLayout raise TextureError {
  if images <= 0 || byte_limit <= 0 {
    raise Invalid("staging needs positive image count and allocation budget")
  }
  let image = self.layout(width, height)
  let row = image.bytes_per_row
  let limit = byte_limit.to_uint64()
  if row > limit {
    raise Limit("one block row exceeds the staging budget")
  }
  let stride = (row + 255) / 256 * 256
  if stride > 0x7fff_ffffUL {
    raise Limit("staging row stride exceeds the host index range")
  }
  let rows = mul_size(image.block_rows.to_uint64(), images.to_uint64())
  if rows - 1 > (limit - row) / stride {
    raise Limit("staging copy exceeds the allocation budget")
  }
  let required = (rows - 1) * stride + row
  let allocated = (required + 3) / 4 * 4
  if allocated > limit {
    raise Limit("mapped buffer alignment exceeds the allocation budget")
  }
  {
    bytes_per_row: stride.to_int(),
    rows_per_image: image.block_rows,
    images,
    tight_row_bytes: row.to_int(),
    tight_bytes: (rows * row).to_int(),
    required_bytes: required.to_int(),
    buffer_bytes: allocated.to_int(),
  }
}

///|
/// Place tightly packed texel blocks into a zero-padded staging buffer.
pub fn StagingLayout::pack(
  self : StagingLayout,
  tight : BytesView,
) -> Bytes raise TextureError {
  if tight.length() != self.tight_bytes {
    raise Invalid("input must contain exactly the requested images")
  }
  if self.tight_bytes == self.buffer_bytes {
    return tight.to_owned()
  }
  let storage = FixedArray::make(self.buffer_bytes, b'\x00')
  for row in 0..<(self.rows_per_image * self.images) {
    let start = row * self.tight_row_bytes
    storage.blit_from_bytesview(
      row * self.bytes_per_row,
      tight[start:start + self.tight_row_bytes],
    )
  }
  storage.unsafe_reinterpret_as_bytes()
}

///|
/// Recover tightly packed data after a GPU readback. Row padding can have
/// any contents. Pass a view starting at the copy offset when suballocating.
pub fn StagingLayout::unpack(
  self : StagingLayout,
  mapped : BytesView,
) -> Bytes raise TextureError {
  if mapped.length() < self.required_bytes {
    raise Truncated("readback ends before the last block row")
  }
  if self.tight_bytes == self.required_bytes {
    return mapped[:self.tight_bytes].to_owned()
  }
  let tight = FixedArray::make(self.tight_bytes, b'\x00')
  for row in 0..<(self.rows_per_image * self.images) {
    let start = row * self.bytes_per_row
    tight.blit_from_bytesview(
      row * self.tight_row_bytes,
      mapped[start:start + self.tight_row_bytes],
    )
  }
  tight.unsafe_reinterpret_as_bytes()
}
