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

///|
// Metadata of a 4x4 PVRTC1 2-bpp file made by KTX-Software 4.4.2.
let pvrtc1_prefix : String = "q0tUWCAyMLsNChoK8JybOwEAAAAEAAAABAAAAAAAAAAAAAAAAQAAAAEAAAAAAAAAaAAAACwAAACUAAAAMAAAAAAAAAAAAAAAAAAAAAAAAADIAAAAAAAAACAAAAAAAAAAIAAAAAAAAAAsAAAAAAAAAAIAKACkAQEABwMAAAgAAAAAAAAAAAA/AAAAAAAAAAAA/////ywAAABLVFh3cml0ZXIAa3R4IGNyZWF0ZSB2NC40LjIgLyBsaWJrdHggdjQuNC4yAA=="

///|
// The same construction using PVRTC2 2-bpp.
let pvrtc2_prefix : String = "q0tUWCAyMLsNChoK8pybOwEAAAAEAAAABAAAAAAAAAAAAAAAAQAAAAEAAAAAAAAAaAAAACwAAACUAAAAMAAAAAAAAAAAAAAAAAAAAAAAAADIAAAAAAAAAAgAAAAAAAAACAAAAAAAAAAsAAAAAAAAAAIAKAClAQEABwMAAAgAAAAAAAAAAAA/AAAAAAAAAAAA/////ywAAABLVFh3cml0ZXIAa3R4IGNyZWF0ZSB2NC40LjIgLyBsaWJrdHggdjQuNC4yAA=="

///|
/// KTX-Software 4.4.2 created these 4x4 PVRTC files using --raw.
/// Only the metadata is needed to check the level size. KDF 1.4 §24.2–24.5
/// specifies two words per axis for PVRTC1 and one per axis for PVRTC2.
test "PVRTC word footprints validate small mips and array layers" {
  let cases = [(pvrtc1_prefix, 32UL, 64UL), (pvrtc2_prefix, 8UL, 32UL)]
  for item in cases {
    let (encoded, small, wide) = item
    let metadata = @base64.decode(encoded)
    assert_eq(open_prefix(metadata, 200UL + small).level(0).span.length, small)
    let prefix = metadata.to_array()
    // Four 8x4 words along x. Only PVRTC1 needs a second encoded row.
    overwrite_le(prefix, 20, 32UL, 4)
    overwrite_le(prefix, 32, 2UL, 4)
    for size in [wide * 2UL, wide * 2UL - 8UL, wide * 2UL + 8UL] {
      overwrite_le(prefix, 88, size, 8)
      overwrite_le(prefix, 96, size, 8)
      let source = Bytes::from_array(prefix)
      if size == wide * 2UL {
        let texture = open_prefix(source, 200UL + size)
        assert_eq(texture.subresource_span(0, 1U, 0U, 0U), {
          offset: wide,
          length: wide,
        })
      } else {
        assert_true(
          (Ok(open_prefix(source, 200UL + size)) catch { error => Err(error) })
          is Err(Invalid(_)),
        )
      }
    }
  }
}

///|
test "PVRTC1 logical dimensions are checked separately from word counts" {
  // These edits keep exactly the same encoded word counts as 4x4. Length
  // checks alone cannot distinguish the invalid PVRTC1 inputs.
  for scheme in [0UL, 2UL, 3UL] {
    for size in [(1UL, 1UL), (8UL, 4UL), (3UL, 4UL), (4UL, 3UL)] {
      let (w, h) = size
      let data = @base64.decode(pvrtc1_prefix).to_array()
      overwrite_le(data, 20, w, 4)
      overwrite_le(data, 24, h, 4)
      overwrite_le(data, 44, scheme, 4)
      if scheme != 0 {
        overwrite_le(data, 80, 196, 8)
      }
      let len = if scheme == 0 { 232UL } else { 228UL }
      let parsed = Ok(open_prefix(Bytes::from_array(data), len)) catch {
        error => Err(error)
      }
      if w == 3 || h == 3 {
        assert_true(
          parsed
          is Err(Invalid("PVRTC1 width and height must be powers of two")),
        )
      } else {
        assert_true(parsed is Ok(_))
      }
    }
  }
  let data = @base64.decode(pvrtc2_prefix).to_array()
  overwrite_le(data, 20, 3, 4)
  overwrite_le(data, 24, 7, 4)
  overwrite_le(data, 88, 16, 8)
  overwrite_le(data, 96, 16, 8)
  let t = open_prefix(Bytes::from_array(data), 216)
  assert_eq(t.level(0).decoded_bytes, 16UL)
}

///|
test "PVRTC uses its known word size for legacy supercompression" {
  // Structural checks inspect the metadata prefix only. Payload decompression
  // is separate. The logical first mip has only one texel block along each axis.
  for item in [(pvrtc1_prefix, 32UL), (pvrtc2_prefix, 8UL)] {
    let (encoded, size) = item
    let prefix = @base64.decode(encoded).to_array()
    let metadata_end = prefix.length().to_uint64()
    let dfd = 104
    prefix[44] = 3
    prefix[dfd + 20] = 0
    overwrite_le(prefix, 80, metadata_end, 8)
    overwrite_le(prefix, 88, 7UL, 8)
    let file_end = metadata_end + 7UL
    assert_eq(
      open_prefix(Bytes::from_array(prefix), file_end).level(0).decoded_bytes,
      size,
    )
    overwrite_le(prefix, 96, size + 8UL, 8)
    assert_true(
      (Ok(open_prefix(Bytes::from_array(prefix), file_end)) catch {
        error => Err(error)
      })
      is Err(Invalid(_)),
    )
    overwrite_le(prefix, 96, size, 8)
    // A 2-bpp word is 8 texels wide, including in older files.
    prefix[dfd + 16] = 3
    assert_true(
      (Ok(open_prefix(Bytes::from_array(prefix), file_end)) catch {
        error => Err(error)
      })
      is Err(Invalid(_)),
    )
  }
}
