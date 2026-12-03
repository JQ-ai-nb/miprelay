///|
pub struct Level {
  mip : Int32
  span : Span
  decoded_bytes : UInt64
  image : ImageLayout
}

///|
/// Parsed metadata and verified mip index. The payload stays with the caller.
pub struct Texture {
  header : Header
  format : Format
  color : Color
  orientation : String
  swizzle : String
  file_size : UInt64
  priv levels : Array[Level]
  priv entries : Map[String, Bytes]
}

///|
fn level_index(
  prefix : BytesView,
  header : Header,
  format : Format,
  total : UInt64,
) -> Array[Level] raise TextureError {
  let images = header.layers.to_uint64() * header.faces.to_uint64()
  let levels = Array::makei(header.levels, mip => {
    let at = header_size + 24 * mip
    let span = { offset: u64(prefix, at), length: u64(prefix, at + 8), }
    let decoded_bytes = u64(prefix, at + 16)
    let w = @cmp.maximum(1, header.width >> mip)
    let h = @cmp.maximum(1, header.height >> mip)
    let image = format.layout(w, h)
    let expected = mul_size(images, image.bytes_per_image)
    if span.length == 0 ||
      decoded_bytes != expected ||
      (header.compression == Raw && span.length != expected) {
      raise Invalid("incorrect byte length for mip \{mip}")
    }
    span.check(total, "mip \{mip}")
    { mip, span, decoded_bytes, image, }
  })
  let alignment = if header.compression == Raw {
    @cmp.maximum(4, format.bytes_per_block).to_uint64()
  } else {
    1UL
  }
  let mut end = header.prelude_size.to_uint64()
  for mip = levels.length() - 1; mip >= 0; mip = mip - 1 {
    let span = levels[mip].span
    if span.offset < end || span.offset - end != padding(end, alignment) {
      raise Invalid("misordered, overlapping or unaligned mip \{mip}")
    }
    end = span.end()
  }
  if end != total {
    raise Invalid("trailing bytes after base level")
  }
  levels
}

///|
/// Open a texture from the metadata prefix and total source length. The caller
/// can supply only the bytes requested by read_header or a complete resource.
pub fn open_prefix(
  prefix : BytesView,
  file_size : UInt64,
  metadata_limit~ : Int32 = 256 * 1024,
) -> Texture raise TextureError {
  let header = read_header(prefix, file_size, metadata_limit~)
  if prefix.length() < header.prelude_size {
    raise Truncated("texture metadata prefix")
  }
  let format = lookup_format(header.vk_format)
  if header.type_size != format.type_size ||
    (header.suggest_mip_generation && format.feature is Some(_)) {
    raise Invalid("incorrect typeSize or mip-generation flag")
  }
  let color = read_color(
    prefix[header.dfd.offset.to_int():header.dfd.end().to_int()],
    format,
    header.compression,
  )
  let entries = read_metadata(
    prefix[header.kvd.offset.to_int():header.kvd.end().to_int()],
  )
  let orientation = known_metadata(entries, "KTXorientation", "rd", 2)
  let valid_orientation = match orientation {
    "rd" | "ru" | "ld" | "lu" => true
    _ => false
  }
  if !valid_orientation || (header.faces == 6 && orientation != "rd") {
    raise Invalid("unsupported KTXorientation for this texture shape")
  }
  let swizzle = known_metadata(entries, "KTXswizzle", "rgba", 4)
  if !swizzle.iter().all(c => "rgba01".contains_char(c)) {
    raise Invalid("invalid KTXswizzle")
  }
  let levels = level_index(prefix, header, format, file_size)
  { header, format, color, orientation, swizzle, file_size, levels, entries, }
}

///|
pub fn open_bytes(
  bytes : BytesView,
  metadata_limit~ : Int32 = 256 * 1024,
) -> Texture raise TextureError {
  open_prefix(bytes, bytes.length().to_uint64(), metadata_limit~)
}

///|
pub fn Texture::metadata(self : Texture, key : String) -> Bytes? {
  self.entries.get(key)
}

///|
pub fn Texture::level(self : Texture, mip : Int32) -> Level raise TextureError {
  guard self.levels.get(mip) is Some(level) else {
    raise Invalid("mip index out of range")
  }
  level
}

///|
/// Byte range of a single layer/face relative to the decoded level buffer.
pub fn Texture::image_in_level(
  self : Texture,
  mip : Int32,
  layer : Int32,
  face : Int32,
) -> Span raise TextureError {
  let level = self.level(mip)
  if layer < 0 ||
    layer >= self.header.layers ||
    face < 0 ||
    face >= self.header.faces {
    raise Invalid("layer or face index out of range")
  }
  let size = level.image.bytes_per_image
  let index = layer.to_uint64() * self.header.faces.to_uint64() +
    face.to_uint64()
  { offset: index * size, length: size, }
}

///|
/// Read just one face or array layer by file offset when no supercompression
/// is used. For Zstd, read the whole selected level and use image_in_level.
pub fn Texture::image_in_file(
  self : Texture,
  mip : Int32,
  layer : Int32,
  face : Int32,
) -> Span raise TextureError {
  if self.header.compression != Raw {
    raise Unsupported(
      "supercompressed levels must be inflated before slicing images",
    )
  }
  let image = self.image_in_level(mip, layer, face)
  { offset: self.level(mip).span.offset + image.offset, length: image.length, }
}
