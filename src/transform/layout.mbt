///|
fn legacy_plane_size(
  texture : @standard.Container,
) -> UInt64 raise TransformError {
  let descriptor = texture.descriptor
  let h = texture.header
  match h.vk_format {
    128 => return 4
    130 => return 8
    0 if descriptor.color_model == 166 => return 16
    0 => raise Invalid("cannot recover missing plane sizes for a custom format")
    code if code >= 1000054000 && code <= 1000054007 => return 8
    _ => ()
  }
  let base = texture.level(0) catch {
    error => raise Invalid(@debug.to_string(error))
  }
  guard descriptor.block_fourth == 1 else {
    raise Invalid("cannot recover missing plane sizes for a 4D block")
  }
  // Divide successively so the inferred footprint never multiplies dimensions.
  let factors = [
    h.layers().to_uint64(),
    h.face_count.to_uint64(),
    ((base.width - 1) / descriptor.block_width + 1).to_uint64(),
    ((base.height - 1) / descriptor.block_height + 1).to_uint64(),
    ((base.depth - 1) / descriptor.block_depth + 1).to_uint64(),
  ]
  let mut size = base.decoded_bytes
  for factor in factors {
    if size % factor != 0 {
      raise Invalid(
        "legacy level length does not define fixed-size texel blocks",
      )
    }
    size /= factor
  }
  if size == 0 || size > 255 {
    raise Invalid("legacy single-plane size cannot be represented in the DFD")
  }
  size
}

///|
fn sized_descriptor(
  texture : @standard.Container,
  input : BytesView,
) -> (Bytes, UInt64) raise TransformError {
  let mut size = 0UL
  for plane in texture.descriptor.plane_sizes {
    size += plane.to_uint().to_uint64()
  }
  let dfd = if size == 0 {
    size = legacy_plane_size(texture)
    let restored = input.to_array()
    restored[20] = size.to_byte()
    Bytes::from_array(restored)
  } else {
    input.to_owned()
  }
  let storage_size = match texture.header.vk_format {
    128 => 4UL
    130 => 8UL
    _ => size
  }
  let alignment = match storage_size % 4UL {
    0 => storage_size
    2 => storage_size * 2UL
    _ => storage_size * 4UL
  }
  (dfd, alignment)
}
