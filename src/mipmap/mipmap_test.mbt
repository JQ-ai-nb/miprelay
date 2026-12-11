///|
test "generated cube array payloads preserve layer and face order through a Zstd KTX2" {
  // Two cubes. In each plane, the first texel is opaque and the other
  // three are transparent saturated red. Only that plane's own color
  // should survive the 2x2 to 1x1 reduction.
  let base = Bytes::makei(12 * 16, i => {
    let plane = i / 16
    let pixel = i / 4 % 4
    match (pixel, i % 4) {
      (0, 0) => plane.to_byte()
      (0, 1) => (220 - plane).to_byte()
      (0, 2) => (plane * 9).to_byte()
      (0, _) | (_, 0) => 255
      _ => 0
    }
  })
  let mips = @mipmap.generate_rgba8(2, 2, base, planes=12, srgb=true)
  let file = @miprelay.write_rgba8(
    2,
    2,
    mips,
    array_layers=2,
    faces=6,
    srgb=true,
    compression=Zstd,
  )
  let image = @standard.open_bytes(file)
  assert_eq(image.header.vk_format, 43U)
  assert_eq(image.descriptor.transfer_function, 2U)
  assert_eq(image.header.levels, 2)
  let last = image.level(1)
  let start = last.span.offset.to_int()
  let decoded = @transform.decode_mip(
    image,
    1,
    file[start:start + last.span.length.to_int()],
    output_limit=48,
  )
  for layer in 0..<2 {
    for face in 0..<6 {
      let number = layer * 6 + face
      let span = image.subresource_span(
        1,
        layer.reinterpret_as_uint(),
        face.reinterpret_as_uint(),
        0U,
      )
      assert_eq(span.length, 4UL)
      let at = span.offset.to_int()
      assert_eq(
        decoded[at:at + 4].to_owned(),
        Bytes::from_array([
          number.to_byte(),
          (220 - number).to_byte(),
          (number * 9).to_byte(),
          64,
        ]),
      )
    }
  }
}

///|
test "linear light and straight alpha have separate observable effects" {
  let black_white = b"\x00\x00\x00\xff\xff\xff\xff\xff"
  assert_eq(@mipmap.generate_rgba8(2, 1, black_white)[1], b"\x80\x80\x80\xff")
  assert_eq(
    @mipmap.generate_rgba8(2, 1, black_white, srgb=true)[1],
    b"\xbc\xbc\xbc\xff",
  )
  let hidden_red = b"\xff\x00\x00\x00\x00\x39\xd1\xff"
  for srgb in [false, true] {
    let levels = @mipmap.generate_rgba8(1, 2, hidden_red, srgb~)
    assert_eq(levels[0], hidden_red)
    assert_eq(levels[1], b"\x00\x39\xd1\x80")
    // Positive coverage that rounds down to zero cannot leave hidden RGB.
    let invisible = b"\xff\x00\x00\x01\x00\xff\x00\x00\x00\x00\xff\x00"
    assert_eq(
      @mipmap.generate_rgba8(3, 1, invisible, srgb~)[1],
      b"\x00\x00\x00\x00",
    )
  }
}

///|
test "odd two dimensional edges and thin levels keep their share of the footprint" {
  // 5x3 impulse at the bottom-right, with opaque black elsewhere. At 2x1,
  // the rightmost source column has weight 2/5 and its row has weight 1/3.
  let grid = Bytes::makei(5 * 3 * 4, i => {
    if i % 4 == 3 || i == 56 {
      255
    } else {
      0
    }
  })
  let mips = @mipmap.generate_rgba8(5, 3, grid)
  assert_eq(mips[1], b"\x00\x00\x00\xff\x22\x00\x00\xff")
  assert_eq(mips[2], b"\x11\x00\x00\xff")
  let strip = b"\x00\x00\x00\xff\x00\x00\x00\xff\x00\xff\x00\xff"
  assert_eq(@mipmap.generate_rgba8(1, 3, strip)[1], b"\x00\x55\x00\xff")
}

///|
test "streaming exposes exact sizes, returns stable buffers and stops at the chosen mip" {
  let base = Bytes::makei(9 * 5 * 8, i => (i % 251).to_byte())
  let stream = @mipmap.stream_rgba8(9, 5, base, planes=2, levels=3)
  let eager = @mipmap.generate_rgba8(9, 5, base, planes=2, levels=3)
  let mut saved = b""
  for i, expected in [(9, 5, 180, 360), (4, 2, 32, 64), (2, 1, 8, 16)] {
    guard stream.next() is Some((layout, data)) else { fail("missing mip") }
    assert_eq(layout.mip, i)
    assert_eq(
      (layout.width, layout.height, layout.plane_bytes, layout.total_bytes),
      expected,
    )
    assert_eq(data, eager[i])
    if i == 1 {
      saved = data
    }
  }
  assert_true(stream.next() is None)
  assert_true(stream.next() is None)
  assert_eq(saved, eager[1])
  assert_eq(eager[0], base)
  let one = @mipmap.generate_rgba8(
    1,
    1,
    b"\xfe\xbe\xab\x00",
    srgb=true,
    byte_limit=4,
  )
  assert_eq(one.length(), 1)
  assert_eq(one[0], b"\xfe\xbe\xab\x00")
}

///|
test "budget covers the base and every returned plane before filtering" {
  // 5x3 + 2x1 + 1x1 = 18 texels per plane.
  let plan = @mipmap.rgba8_layout(5, 3, planes=2, byte_limit=144)
  assert_eq(plan.length(), 3)
  let below = Ok(@mipmap.rgba8_layout(5, 3, planes=2, byte_limit=143)) catch {
    e => Err(e)
  }
  assert_true(below is Err(@mipmap.Limit(_)))
  assert_eq(
    @mipmap.rgba8_layout(5, 3, planes=2, levels=2, byte_limit=136).length(),
    2,
  )
  for dims in [(0, 1, 1), (1, -1, 1), (1, 1, 0)] {
    let (w, h, p) = dims
    let bad = Ok(@mipmap.rgba8_layout(w, h, planes=p)) catch { e => Err(e) }
    assert_true(bad is Err(@mipmap.Invalid(_)))
  }
  for count in [0, -1, 4] {
    let bad = Ok(@mipmap.rgba8_layout(5, 3, levels=count)) catch { e => Err(e) }
    assert_true(bad is Err(@mipmap.Invalid(_)))
  }
  for dims in [(2147483647, 2147483647, 1), (2, 2, 2147483647)] {
    let (w, h, p) = dims
    let bad = Ok(@mipmap.rgba8_layout(w, h, planes=p, byte_limit=2147483647)) catch {
      e => Err(e)
    }
    assert_true(bad is Err(@mipmap.Limit(_)))
  }
  for bad_length in [11, 13] {
    let bad = Ok(@mipmap.generate_rgba8(3, 1, Bytes::make(bad_length, 0))) catch {
      e => Err(e)
    }
    assert_true(bad is Err(@mipmap.Invalid(_)))
  }
}
