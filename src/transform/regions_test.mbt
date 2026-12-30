///|
fn volume_tile(
  key : @standard.SubresourceKey,
  x : UInt32,
  y : UInt32,
  width : UInt32,
  height : UInt32,
) -> @transform.RegionSelection {
  { key, rect: { x, y, width, height, }, }
}

///|
test "raw tiles share overlapping, nested and adjacent bytes but never bridge gaps" {
  let file = two_layer_volume()
  let key = pick_block(0, 0, 0)
  let left = volume_tile(key, 1, 0, 3, 2)
  let tiles = [
    volume_tile(key, 4, 2, 1, 1),
    left,
    volume_tile(key, 2, 0, 2, 1),
    volume_tile(key, 3, 0, 2, 2),
    volume_tile(key, 0, 2, 1, 1),
    left,
  ]
  let plan = @transform.plan_regions(
    manifest_only(file),
    tiles,
    wire_limit=10,
    decoded_limit=0,
    output_limit=20,
    max_requests=3,
  )
  // The 5x3 plane starts at file offset 208. The union covers pixels
  // 1..4, 6..10 and 14, including a run crossing a row boundary.
  let reads : Array[@standard.Span] = []
  let pixels = plan.execute(span => {
    reads.push(span)
    fetched(file, span)
  })
  assert_eq(reads, [
    { offset: 209, length: 4, },
    { offset: 214, length: 5, },
    { offset: 222, length: 1, },
  ])
  assert_eq(
    (plan.wire_bytes, plan.decoded_bytes, plan.output_bytes),
    (10, 0, 20),
  )
  let crop = b"\x01\x02\x03\x06\x07\x08"
  assert_eq(pixels, b"\x0e" + crop + b"\x02\x03\x03\x04\x08\x09\x0a" + crop)
  for i, pair in [(0, 1), (1, 6), (7, 2), (9, 4), (13, 1), (14, 6)] {
    let (at, size) = pair
    assert_eq(plan.output_span(i), {
      offset: at.to_uint64(),
      length: size.to_uint64(),
    })
  }
}

///|
test "two compressed mips supply repeated tiles from different layers and depth slices" {
  let far = volume_tile(pick_block(0, 1, 4), 1, 1, 3, 2)
  let tiles = [
    far,
    volume_tile(pick_block(2, 1, 0), 0, 0, 1, 1),
    volume_tile(pick_block(0, 0, 2), 4, 2, 1, 1),
    far,
  ]
  for encoding in [@transform.Zlib(6), Zstd(3)] {
    let file = @transform.rebuild(two_layer_volume(), encoding~)
    let index = manifest_only(file)
    let tail = index.level(2).span
    let base = index.level(0).span
    let wire = (tail.length + base.length).to_int()
    let plan = @transform.plan_regions(
      index,
      tiles,
      wire_limit=wire,
      decoded_limit=152,
      output_limit=14,
      max_requests=2,
    )
    assert_eq(plan.read_count(), 2)
    assert_eq(plan.request(0), tail)
    assert_eq(plan.request(1), base)
    assert_eq(
      (plan.wire_bytes, plan.decoded_bytes, plan.output_bytes),
      (wire, 152, 14),
    )
    let reader = plan.reader()
    reader.accept(fetched(file, tail), range=tail)
    let frame = fetched(file, base)
    let damaged = frame.to_array()
    damaged[frame.length() - 1] = damaged[frame.length() - 1] ^ 0x01
    let rejected = Ok(reader.accept(Bytes::from_array(damaged), range=base)) catch {
      e => Err(e)
    }
    assert_true(rejected is Err(Codec(_)))
    assert_eq(reader.next_request(), Some(base))
    assert_true((Ok(reader.finish()) catch { e => Err(e) }) is Err(Invalid(_)))
    reader.accept(frame, range=base)
    // Last slice starts at value 135; the other selected pixel is 30+14.
    let expected = b"\x8d\x8e\x8f\x92\x93\x94"
    let result = reader.finish()
    assert_eq(result.length(), 14)
    assert_eq(result, expected + b"Y\x2c" + expected)
  }
}

///|
test "region limits charge the union on wire and duplicate pixels on output" {
  let key = pick_block(0, 0, 0)
  let a = volume_tile(key, 0, 0, 2, 2)
  let tiles = [a, volume_tile(key, 1, 0, 2, 2), a]
  for encoding in [@transform.Raw, Zstd(1), Zlib(6)] {
    let source = two_layer_volume()
    let file = if encoding is Raw {
      source
    } else {
      @transform.rebuild(source, encoding~)
    }
    let index = manifest_only(file)
    let wire = if encoding is Raw {
      6
    } else {
      index.level(0).span.length.to_int()
    }
    let decoded = if encoding is Raw { 0 } else { 150 }
    let reads = if encoding is Raw { 2 } else { 1 }
    let limits = [
      (wire - 1, decoded, 12, reads),
      (wire, decoded, 11, reads),
      (wire, decoded, 12, reads - 1),
    ]
    if decoded > 0 {
      limits.push((wire, decoded - 1, 12, reads))
    }
    for args in limits {
      let (wire_limit, decoded_limit, output_limit, max_requests) = args
      let result = Ok(
        @transform.plan_regions(
          index,
          tiles,
          wire_limit~,
          decoded_limit~,
          output_limit~,
          max_requests~,
        ),
      ) catch {
        e => Err(e)
      }
      assert_true(result is Err(Limit(_)))
    }
    let exact = @transform.plan_regions(
      index,
      tiles,
      wire_limit=wire,
      decoded_limit=decoded,
      output_limit=12,
      max_requests=reads,
    )
    let left = b"\x00\x01\x05\x06"
    assert_eq(
      exact.execute(s => fetched(file, s)),
      left + b"\x01\x02\x06\x07" + left,
    )
  }
}

///|
test "empty region plan requires no I/O and a late invalid tile fails planning" {
  let index = manifest_only(two_layer_volume())
  let empty = @transform.plan_regions(
    index,
    [],
    wire_limit=0,
    decoded_limit=0,
    output_limit=0,
    max_requests=0,
  )
  assert_eq(empty.execute(_ => raise Disconnected("unexpected read")), b"")
  assert_true(
    (Ok(@transform.plan_regions(index, [], max_requests=-1)) catch {
      e => Err(e)
    })
    is Err(Invalid(_)),
  )
  let key = pick_block(0, 0, 0)
  let good = volume_tile(key, 1, 0, 1, 1)
  for
    bad in [
      volume_tile(key, 4, 2, 2, 1),
      volume_tile(key, 0, 0, 1, 0),
      volume_tile(key, 1, 0, 0xffff_ffff, 1),
      volume_tile(pick_block(1, 1, 2), 0, 0, 1, 1),
      volume_tile(pick_block(3, 0, 0), 0, 0, 1, 1),
    ] {
    let result = Ok(@transform.plan_regions(index, [good, bad])) catch {
      e => Err(e)
    }
    assert_true(result is Err(Invalid(_)))
  }
}

///|
test "full rows beyond 4 GiB collapse before the partial-row work cap" {
  // Describe a large virtual R8 array using only a header and one DFD.
  let prefix = @buffer.Buffer()
  prefix.write_bytesview(b"\xabKTX 20\xbb\r\n\x1a\n")
  for word in [9U, 1, 2, 65537, 0, 32769, 1, 1, 0, 104, 44, 0, 0] {
    prefix.write_uint_le(word)
  }
  prefix.write_uint64_le(0)
  prefix.write_uint64_le(0)
  let size = 131074UL * 32769
  for word in [148UL, size, size] {
    prefix.write_uint64_le(word)
  }
  prefix.write_bytesview(two_layer_volume()[152:196])
  let image = @standard.open_prefix(prefix.to_bytes(), 148 + size)
  let key = pick_block(0, 32768, 0)
  let whole = volume_tile(key, 0, 0, 2, 65537)
  let plan = @transform.plan_regions(image, [whole], max_requests=1)
  assert_eq(plan.request(0), { offset: 4295032980UL, length: 131074UL, })
  let narrow = volume_tile(key, 1, 0, 1, 65537)
  let refused = Ok(@transform.plan_regions(image, [narrow])) catch {
    e => Err(e)
  }
  assert_true(refused is Err(Limit(_)))
}

///|
test "a request cap splits a shared raw row but cannot truncate a compressed frame" {
  let source = two_layer_volume()
  let key = pick_block(0, 0, 0)
  let tiles = [volume_tile(key, 2, 0, 3, 2), volume_tile(key, 0, 0, 4, 2)]
  let plan = @transform.plan_regions(
    manifest_only(source),
    tiles,
    max_request_bytes=3,
    max_requests=4,
  )
  let spans : Array[@standard.Span] = []
  let pixels = plan.execute(span => {
    spans.push(span)
    fetched(source, span)
  })
  assert_eq(spans, [
    { offset: 208, length: 3, },
    { offset: 211, length: 3, },
    { offset: 214, length: 3, },
    { offset: 217, length: 1, },
  ])
  assert_eq(pixels, b"\x02\x03\x04\x07\x08\x09\x00\x01\x02\x03\x05\x06\x07\x08")
  for encoding in [@transform.Zlib(6), Zstd(3)] {
    let file = @transform.rebuild(source, encoding~)
    let index = manifest_only(file)
    let size = index.level(0).span.length.to_int()
    let too_short = Ok(
      @transform.plan_regions(index, tiles, max_request_bytes=size - 1),
    ) catch {
      e => Err(e)
    }
    assert_true(too_short is Err(Limit(_)))
    let exact = @transform.plan_regions(index, tiles, max_request_bytes=size)
    assert_eq(exact.read_count(), 1)
    assert_eq(exact.execute(span => fetched(file, span)), pixels)
  }
}

///|
test "all 90 rectangles on the R8 plane match an independent pixel walk" {
  let tiles : Array[@transform.RegionSelection] = []
  let oracle = @buffer.Buffer()
  let key = pick_block(0, 0, 1)
  for top in 0..<3 {
    for left in 0..<5 {
      for bottom in (top + 1)..<4 {
        for right in (left + 1)..<6 {
          tiles.push(
            volume_tile(
              key,
              left.reinterpret_as_uint(),
              top.reinterpret_as_uint(),
              (right - left).reinterpret_as_uint(),
              (bottom - top).reinterpret_as_uint(),
            ),
          )
          for y in top..<bottom {
            for x in left..<right {
              oracle.write_byte((15 + 5 * y + x).to_byte())
            }
          }
        }
      }
    }
  }
  let expected = oracle.to_bytes()
  assert_eq(tiles.length(), 90)
  for encoding in [@transform.Raw, Zstd(1), Zlib(1)] {
    let file = @transform.rebuild(two_layer_volume(), encoding~)
    let index = manifest_only(file)
    let plan = @transform.plan_regions(index, tiles, max_requests=1)
    assert_eq(plan.read_count(), 1)
    assert_eq(plan.execute(s => fetched(file, s)), expected)
  }
}
