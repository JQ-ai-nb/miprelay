///|
test "RGB8 uses the least common multiple of the block size and four" {
  let prefix = @base64.decode(rgb8_prefix)
  let texture = open_prefix(prefix, 621UL)
  assert_eq(texture.header.vk_format, 23U)
  assert_eq(texture.level_alignment, 12UL)
  assert_eq(texture.level(0).span, { offset: 348UL, length: 273UL, })
  assert_eq(texture.level(2).span.offset, 276UL)
}

///|
test "1D arrays and UInt64 mip offsets do not require a resident payload" {
  let raw = @base64.decode(array_prefix)
  let texture = open_prefix(raw, 274UL)
  assert_eq(texture.header.height, 0U)
  assert_eq(texture.header.layer_count, 2U)
  assert_eq(texture.subresource_span(0, 1U, 0U, 0U), {
    offset: 9UL,
    length: 9UL,
  })
  let updated = raw.to_array()
  overwrite_le(updated, 20, 0xffff_ffffUL, 4)
  let mut file_end = texture.header.prelude_size.to_uint64()
  for mip = 2; mip >= 0; mip = mip - 1 {
    file_end += padding(file_end, 4UL)
    let length = (0xffff_ffffU >> mip).to_uint64() * 2UL
    let start = 80 + mip * 24
    overwrite_le(updated, start, file_end, 8)
    overwrite_le(updated, start + 8, length, 8)
    overwrite_le(updated, start + 16, length, 8)
    file_end += length
  }
  let extended = open_prefix(Bytes::from_array(updated), file_end)
  assert_true(extended.level(0).span.offset > 0xffff_ffffUL)
  assert_eq(extended.level(0).span.length, 0x1_ffff_fffeUL)
  assert_true(
    (Ok(open_prefix(Bytes::from_array(updated), file_end - 1UL)) catch {
      err => Err(err)
    })
    is Err(Truncated(_)),
  )
}

///|
fn overwrite_le(
  data : Array[Byte],
  at : Int32,
  value : UInt64,
  width : Int32,
) -> Unit {
  for i in 0..<width {
    data[at + i] = ((value >> (8 * i)) & 0xffUL).to_uint().to_byte()
  }
}

///|
test "zlib volumes expose block-depth subresources before inflation" {
  let raw = @base64.decode(volume_prefix)
  let texture = open_prefix(raw, 1721UL)
  assert_eq(texture.header.scheme, 3U)
  assert_eq(texture.level(1).depth, 2U)
  assert_eq(texture.level(0).decoded_bytes, 1260UL)
  assert_eq(texture.subresource_span(0, 0U, 0U, 4U), {
    offset: 1008UL,
    length: 252UL,
  })
}

///|
test "BasisLZ exposes indexed colour and alpha slices with absolute offsets" {
  let prefix = @base64.decode(basis_prefix)
  let texture = open_prefix(prefix, 811UL)
  assert_eq(texture.header.scheme, 1U)
  assert_eq(texture.descriptor.color_model, 163U)
  assert_eq(texture.descriptor.sample(1).bit_offset, 64U)
  assert_eq(texture.descriptor.sample(1).bit_length, 64U)
  assert_eq(texture.header.sgd, { offset: 296UL, length: 457UL, })
  let global = texture.basis_global.unwrap()
  assert_eq(global.image_count, 6UL)
  assert_eq(global.endpoints, { offset: 436UL, length: 104UL, })
  let image = global.image(0, 1U, 0U, 0U)
  assert_eq(image.rgb, { offset: 793UL, length: 9UL, })
  assert_eq(image.alpha, Some({ offset: 802UL, length: 9UL, }))
  let mutated = prefix.to_array()
  overwrite_le(mutated, 320, 0xffff_ffffUL, 4)
  assert_true(
    (Ok(open_prefix(Bytes::from_array(mutated), 811UL)) catch {
      err => Err(err)
    })
    is Err(Truncated(_)),
  )
}

///|
test "legacy BasisLZ descriptors with zero plane sizes remain readable" {
  let prefix = @base64.decode(basis_prefix)
  let changed = prefix.to_array()
  for i in 172..<180 {
    changed[i] = 0
  }
  let texture = open_prefix(Bytes::from_array(changed), 811UL)
  assert_eq(texture.basis_global.unwrap().image_count, 6UL)
}
