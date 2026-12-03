///|
pub struct Color {
  model : Int32
  primaries : Int32
  transfer : Int32
  premultiplied_alpha : Bool
}

///|
fn padding(offset : UInt64, alignment : UInt64) -> UInt64 {
  (alignment - offset % alignment) % alignment
}

///|
fn read_color(
  dfd : BytesView,
  format : Format,
  scheme : Supercompression,
) -> Color raise TextureError {
  if u32(dfd, 0).to_uint64() != dfd.length().to_uint64() || u32(dfd, 4) != 0 {
    raise Invalid("invalid basic data format descriptor")
  }
  let block = u32(dfd, 8)
  let block_size = (block >> 16).reinterpret_as_int()
  if (block & 0xffff) != 2 ||
    block_size < 40 ||
    block_size > dfd.length() - 4 ||
    (block_size - 24) % 16 != 0 {
    raise Invalid("invalid basic descriptor version or sample count")
  }
  let model = dfd[12].to_int()
  let transfer = dfd[14].to_int()
  if model != format.color_model ||
    (format.srgb && transfer != 2) ||
    dfd[16].to_int() + 1 != format.block_width ||
    dfd[17].to_int() + 1 != format.block_height ||
    dfd[18] != 0 ||
    dfd[19] != 0 {
    raise Invalid("descriptor conflicts with VkFormat")
  }
  let plane_size = dfd[20].to_int()
  // Older revision 2.0 writers left the plane size zero for supercompressed data.
  if plane_size != format.bytes_per_block &&
    !(scheme == Zstd && plane_size == 0) {
    raise Invalid("descriptor plane size conflicts with VkFormat")
  }
  for i = 21; i < 28; i = i + 1 {
    if dfd[i] != 0 {
      raise Unsupported("multi-plane texture")
    }
  }
  for i = 28; i < block_size + 4; i = i + 16 {
    let offset = (u32(dfd, i) & 0xffff).reinterpret_as_int()
    let width = dfd[i + 2].to_int() + 1
    if offset + width > format.bytes_per_block * 8 {
      raise Invalid("descriptor sample exceeds the texel block")
    }
  }
  let mut at = block_size + 4
  while at < dfd.length() {
    if dfd.length() - at < 8 {
      raise Invalid("truncated extra descriptor")
    }
    let size = (u32(dfd, at + 4) >> 16).reinterpret_as_int()
    if size < 8 || size % 4 != 0 || size > dfd.length() - at {
      raise Invalid("invalid extra descriptor length")
    }
    at += size
  }
  {
    model,
    primaries: dfd[13].to_int(),
    transfer,
    premultiplied_alpha: (dfd[15] & 1) != 0,
  }
}

///|
fn read_metadata(bytes : BytesView) -> Map[String, Bytes] raise TextureError {
  let result : Map[String, Bytes] = Map([])
  let mut at = 0
  while at < bytes.length() {
    if bytes.length() - at < 4 {
      raise Invalid("incomplete key/value length")
    }
    let length = int_field(u32(bytes, at), "key/value length")
    at += 4
    let pad = padding(length.to_uint64(), 4).to_int()
    if length < 2 ||
      length > bytes.length() - at ||
      pad > bytes.length() - at - length {
      raise Invalid("key/value entry exceeds metadata")
    }
    let entry = bytes[at:at + length]
    let mut zero = 0
    while zero < entry.length() && entry[zero] != 0 {
      zero += 1
    }
    if zero == 0 ||
      zero == entry.length() ||
      (zero >= 3 && entry[:3] == b"\xef\xbb\xbf"[:]) {
      raise Invalid("missing or invalid metadata key")
    }
    let key = @utf8.decode(entry[:zero]) catch {
      _ => raise Invalid("metadata key is not UTF-8")
    }
    if result.contains(key) {
      raise Invalid("duplicate metadata key \{key}")
    }
    result[key] = entry[zero + 1:].to_owned()
    at += length
    for i = 0; i < pad; i = i + 1 {
      if bytes[at + i] != 0 {
        raise Invalid("nonzero key/value padding")
      }
    }
    at += pad
  }
  result
}

///|
fn known_metadata(
  values : Map[String, Bytes],
  key : String,
  default : String,
  width : Int32,
) -> String raise TextureError {
  guard values.get(key) is Some(bytes) else { return default }
  if bytes.length() != width &&
    !(bytes.length() == width + 1 && bytes[width] == 0) {
    raise Invalid("invalid length of \{key}")
  }
  @utf8.decode(bytes[:width]) catch {
    _ => raise Invalid("\{key} is not UTF-8")
  }
}
