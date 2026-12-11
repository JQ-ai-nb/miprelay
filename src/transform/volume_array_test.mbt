///|
// A hand-laid KTX2 file: R8_UNORM, width 5, height 3, depth 5, two layers.
// The 80-byte header, three index records and 44-byte basic DFD end at 196.
// Logical levels 0, 1, 2 contain 150, 8, 2 bytes, stored smallest first.
fn two_layer_volume() -> Bytes {
  let b = @buffer.Buffer()
  b.write_bytesview(b"\xabKTX 20\xbb\r\n\x1a\n")
  for word in [9U, 1, 5, 3, 5, 2, 1, 3, 0, 152, 44, 0, 0] {
    b.write_uint_le(word)
  }
  b.write_uint64_le(0)
  b.write_uint64_le(0)
  for pair in [(208UL, 150UL), (200UL, 8UL), (196UL, 2UL)] {
    b.write_uint64_le(pair.0)
    b.write_uint64_le(pair.1)
    b.write_uint64_le(pair.1)
  }
  // Basic RGBSDA descriptor with one 8-bit red channel.
  for word in [44U, 0, 0x280002, 0x010101, 0, 1, 0, 0x070000, 0, 0, 255] {
    b.write_uint_le(word)
  }
  b.write_bytesview(b"XY\x00\x00aAbBcCdD")
  for i in 0..<150 {
    b.write_byte(i.to_byte())
  }
  b.to_bytes()
}

///|
fn encoded_range(file : Bytes, level : @standard.Level) -> BytesView {
  let at = level.span.offset.to_int()
  file[at:at + level.span.length.to_int()]
}

///|
test "cropped volume array preserves every layer and depth slice across codecs" {
  let source = two_layer_volume()
  let index = @standard.open_bytes(source)
  // The last base-level slice occupies bytes 135..150 within its mip.
  let last = index.subresource_span(0, 1U, 0U, 4U)
  assert_eq(last, { offset: 135UL, length: 15UL, })
  let base = encoded_range(source, index.level(0))
  assert_eq(base[135], 135)
  assert_eq(base[149], 149)
  let compressed = @transform.rebuild(source, encoding=Zlib(6))
  for conversion in [(@transform.Raw, 0U), (Zstd(3), 2U), (Zlib(6), 3U)] {
    let (codec, scheme) = conversion
    // No need to decode the 150-byte base to keep levels 1 and 2.
    let crop = @transform.rebuild(
      compressed,
      first=1,
      count=2,
      encoding=codec,
      decoded_limit=8,
    )
    let c = @standard.open_bytes(crop)
    assert_eq((c.header.width, c.header.height, c.header.depth), (2U, 1U, 2U))
    assert_eq(c.header.scheme, scheme)
    assert_eq(c.header.layer_count, 2U)
    assert_eq(c.header.levels, 2)
    let bytes = @transform.decode_mip(
      c,
      0,
      encoded_range(crop, c.level(0)),
      output_limit=8,
    )
    // Hand-labelled independently of the implementation's stride calculation.
    for
      item in [
        (0U, 0U, 0, b"aA"),
        (0U, 1U, 2, b"bB"),
        (1U, 0U, 4, b"cC"),
        (1U, 1U, 6, b"dD"),
      ] {
      let (layer, depth, at, tag) = item
      assert_eq(c.subresource_span(0, layer, 0U, depth), {
        offset: at.to_uint64(),
        length: 2UL,
      })
      assert_eq(bytes[at:at + 2].to_owned(), tag)
    }
    let smallest = @transform.decode_mip(
      c,
      1,
      encoded_range(crop, c.level(1)),
      output_limit=2,
    )
    assert_eq(smallest, b"XY")
    assert_eq(c.subresource_span(1, 1U, 0U, 0U), { offset: 1UL, length: 1UL, })
  }
}

///|
test "volume crop rejects invalid indices and a short decoded budget, then accepts the exact bounds" {
  let source = two_layer_volume()
  let c = @standard.open_bytes(source)
  for
    item in [
      (1, 2U, 0U, 0U),
      (1, 0U, 1U, 0U),
      (1, 0U, 0U, 2U),
      (2, 1U, 0U, 1U),
      (3, 0U, 0U, 0U),
    ] {
    let (mip, layer, face, depth) = item
    let err = Ok(c.subresource_span(mip, layer, face, depth)) catch {
      e => Err(e)
    }
    assert_true(err is Err(Invalid(_)))
  }
  let beyond = Ok(@transform.rebuild(source, first=2, count=2)) catch {
    e => Err(e)
  }
  assert_true(beyond is Err(Invalid(_)))
  let short = Ok(
    @transform.rebuild(
      source,
      first=1,
      count=2,
      encoding=Zlib(1),
      decoded_limit=7,
    ),
  ) catch {
    e => Err(e)
  }
  assert_true(short is Err(Limit(_)))
  let end = @transform.rebuild(
    source,
    first=2,
    count=1,
    encoding=Zlib(1),
    decoded_limit=2,
  )
  let cropped = @standard.open_bytes(end)
  assert_eq((cropped.header.levels, cropped.header.depth), (1, 1U))
  assert_eq(
    @transform.decode_mip(cropped, 0, encoded_range(end, cropped.level(0))),
    b"XY",
  )
}
