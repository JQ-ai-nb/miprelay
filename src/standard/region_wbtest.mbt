///|
/// One mip in a known layout. The test specifies the byte length and absolute
/// start independently from the planner. The DFDs come from Khronos' R8 array
/// fixture and BC3 texture shipped with this project.
fn region_input(
  width : UInt64,
  height : UInt64,
  depth : UInt64,
  layers : UInt64,
  faces : UInt64,
  file_bytes : UInt64,
  bc3~ : Bool = false,
) -> Container raise {
  let dfd = if bc3 {
    @base64.decode(
      "PAAAAAAAAAACADgAggEBAAMDAAAQAAAAAAAAAAAAPw8AAAAAAAAAAP////9AAD8AAAAAAAAAAAD/////",
    )
  } else {
    @base64.decode(array_prefix)[152:196].to_owned()
  }
  let raw = Array::make(104 + dfd.length(), b'\x00')
  for i, b in identifier {
    raw[i] = b
  }
  for i, b in dfd {
    raw[104 + i] = b
  }
  overwrite_le(raw, 12, if bc3 { 137UL } else { 9UL }, 4)
  overwrite_le(raw, 16, 1, 4)
  overwrite_le(raw, 20, width, 4)
  overwrite_le(raw, 24, height, 4)
  overwrite_le(raw, 28, depth, 4)
  overwrite_le(raw, 32, layers, 4)
  overwrite_le(raw, 36, faces, 4)
  overwrite_le(raw, 40, 1, 4)
  overwrite_le(raw, 48, 104, 4)
  overwrite_le(raw, 52, dfd.length().to_uint64(), 4)
  let payload = if bc3 { 176UL } else { 148UL }
  overwrite_le(raw, 80, payload, 8)
  overwrite_le(raw, 88, file_bytes, 8)
  overwrite_le(raw, 96, file_bytes, 8)
  open_prefix(Bytes::from_array(raw), payload + file_bytes)
}

///|
fn tile(x : UInt32, y : UInt32, width : UInt32, height : UInt32) -> TexelRect {
  { x, y, width, height, }
}

///|
test "every rectangle of an RGB8 mip reproduces its selected texels" {
  let image = open_prefix(@base64.decode(rgb8_prefix), 621)
  // Independent reference map for each mip: file position, width and height.
  for entry in [(0, 348, 13, 7), (1, 288, 6, 3), (2, 276, 3, 1)] {
    let (mip, base, w, h) = entry
    for y in 0..<h {
      for x in 0..<w {
        for bottom in (y + 1)..<(h + 1) {
          for right in (x + 1)..<(w + 1) {
            let cols = right - x
            let rows = bottom - y
            let area = tile(
              x.reinterpret_as_uint(),
              y.reinterpret_as_uint(),
              cols.reinterpret_as_uint(),
              rows.reinterpret_as_uint(),
            )
            // The want list indexes each byte of each individual texel. It
            // makes no assumptions about how the planner chooses its spans.
            let want : Array[Int32] = []
            for yy in y..<bottom {
              for xx in x..<right {
                let at = base + 3 * (yy * w + xx)
                for channel in 0..<3 {
                  want.push(at + channel)
                }
              }
            }
            for cap in [5UL, 18UL, 128UL] {
              let p = image.plan_raw_region(
                select_raw(mip, 0),
                area,
                max_request_bytes=cap,
              )
              assert_eq(p.row_bytes, (3 * cols).to_uint64())
              assert_eq(p.block_rows, rows.to_uint64())
              assert_eq(p.output_bytes, want.length().to_uint64())
              let actual : Array[Int32] = []
              for span in p.requests {
                assert_true(
                  span.length > 0 && span.length <= cap && span.length % 3 == 0,
                )
                for off in 0..<span.length.to_int() {
                  actual.push(span.offset.to_int() + off)
                }
              }
              assert_eq(actual, want)
            }
          }
        }
      }
    }
  }
}

///|
test "terminal partial BC3 blocks are addressed at the logical right and bottom edges" {
  // A 13x9 BC3 image has four 16-byte blocks per row and three rows.
  let image = region_input(13, 9, 0, 0, 1, 192, bc3=true)
  let last = image.plan_raw_region(select_raw(0, 0), tile(8, 4, 5, 5))
  assert_eq(last.row_bytes, 32UL)
  assert_eq(last.block_rows, 2UL)
  assert_eq(last.output_bytes, 64UL)
  assert_eq(last.requests, [
    { offset: 272, length: 32, },
    { offset: 336, length: 32, },
  ])
  let corner = image.plan_raw_region(select_raw(0, 0), tile(12, 8, 1, 1))
  assert_eq(corner.requests, [{ offset: 352, length: 16, }])
  let whole = image.plan_raw_region(
    select_raw(0, 0),
    tile(0, 0, 13, 9),
    max_request_bytes=79,
  )
  assert_eq(whole.requests, [
    { offset: 176, length: 64, },
    { offset: 240, length: 64, },
    { offset: 304, length: 64, },
  ])
  for
    bad in [
      tile(1, 0, 4, 4),
      tile(0, 1, 4, 4),
      tile(0, 0, 5, 4),
      tile(0, 0, 4, 5),
      tile(8, 4, 6, 5),
    ] {
    let caught = Ok(image.plan_raw_region(select_raw(0, 0), bad)) catch {
      e => Err(e)
    }
    assert_true(caught is Err(Invalid(_)))
  }
}

///|
test "stored row order respects array, depth and cube-face strides" {
  // R8 planes contain distinct, unpadded 5x3 images, four slices per layer.
  let volume = region_input(5, 3, 4, 2, 1, 120)
  let key = select_raw(0, 1, depth=2)
  let chosen = volume.plan_raw_region(key, tile(1, 1, 3, 2))
  assert_eq(chosen.requests, [
    { offset: 244, length: 3, },
    { offset: 249, length: 3, },
  ])
  // cube 1, face 4 is the eleventh 3x3 plane; 148 + 90 = 238.
  let cube = region_input(3, 3, 0, 2, 6, 108)
  let corner = cube.plan_raw_region(select_raw(0, 1, face=4), tile(2, 0, 1, 3))
  assert_eq(corner.requests, [
    { offset: 240, length: 1, },
    { offset: 243, length: 1, },
    { offset: 246, length: 1, },
  ])
  for
    bad in [
      select_raw(1, 1, depth=2),
      select_raw(0, 2),
      select_raw(0, 0, depth=4),
    ] {
    let result = Ok(volume.plan_raw_region(bad, tile(0, 0, 1, 1))) catch {
      e => Err(e)
    }
    assert_true(result is Err(Invalid(_)))
  }
}

///|
test "tile budgets prevent excessive request or output allocation before returning a plan" {
  let key = select_raw(0, 0)
  let image = region_input(13, 9, 0, 0, 1, 192, bc3=true)
  let area = tile(4, 0, 8, 9)
  // Two blocks per partial row; a 31-byte request cannot carry two blocks.
  let fit = image.plan_raw_region(
    key,
    area,
    max_request_bytes=31,
    max_output_bytes=96,
    max_requests=6,
  )
  assert_eq(fit.requests.length(), 6)
  for limits in [(15UL, 96UL, 6), (31UL, 95UL, 6), (31UL, 96UL, 5)] {
    let (max_request_bytes, max_output_bytes, max_requests) = limits
    let failed = Ok(
      image.plan_raw_region(
        key,
        area,
        max_request_bytes~,
        max_output_bytes~,
        max_requests~,
      ),
    ) catch {
      e => Err(e)
    }
    assert_true(failed is Err(Limit(_)))
  }
  for limits in [(0UL, 1UL, 1), (1UL, 0UL, 1), (1UL, 1UL, 0), (1UL, 1UL, -1)] {
    let (max_request_bytes, max_output_bytes, max_requests) = limits
    let failed = Ok(
      image.plan_raw_region(
        key,
        area,
        max_request_bytes~,
        max_output_bytes~,
        max_requests~,
      ),
    ) catch {
      e => Err(e)
    }
    assert_true(failed is Err(Invalid(_)))
  }
  // Its complete area spans almost 16 EiB, but the metadata fits in 148 bytes.
  let huge = region_input(
    4294967295, 4294967295, 0, 0, 1, 18446744065119617025UL,
  )
  let distant = huge.plan_raw_region(key, tile(4294967294, 4294967294, 1, 1))
  assert_eq(distant.requests, [{ offset: 18446744065119617172UL, length: 1, }])
  // A skinny tile would require 65,537 distinct requests even with no byte cap.
  let too_many = Ok(
    huge.plan_raw_region(key, tile(0, 0, 1, 65537), max_requests=999999),
  ) catch {
    e => Err(e)
  }
  assert_true(too_many is Err(Limit(_)))
  let too_wide = Ok(huge.plan_raw_region(key, tile(4294967294, 0, 2, 1))) catch {
    e => Err(e)
  }
  assert_true(too_wide is Err(Invalid(_)))
  // A near-UInt64 maximum request cap rounds down without wrapping.
  let plain = huge.plan_raw_region(
    key,
    tile(2, 0, 3, 1),
    max_request_bytes=0xffff_ffff_ffff_ffffUL,
  )
  assert_eq(plain.requests, [{ offset: 150, length: 3, }])
}

///|
test "tile extraction rejects supercompressed, PVRTC and multi-plane inputs" {
  for
    sample in [
      (volume_prefix, 1721UL),
      (basis_prefix, 811UL),
      (pvrtc1_prefix, 232UL),
      (pvrtc2_prefix, 208UL),
    ] {
    let image = open_prefix(@base64.decode(sample.0), sample.1)
    let bad = Ok(image.plan_raw_region(select_raw(0, 0), tile(0, 0, 1, 1))) catch {
      e => Err(e)
    }
    assert_true(bad is Err(Unsupported(_)))
  }
  let raw = @base64.decode(rgb8_prefix).to_array()
  // Keep the total block size at three, redistribute it across two planes.
  raw[152 + 20] = 2
  raw[152 + 21] = 1
  let image = open_prefix(Bytes::from_array(raw), 621)
  let planes = Ok(image.plan_raw_region(select_raw(0, 0), tile(0, 0, 1, 1))) catch {
    e => Err(e)
  }
  assert_true(planes is Err(Unsupported(_)))
  let empty = region_input(1, 1, 0, 0, 1, 1)
  for bad in [tile(0, 0, 0, 1), tile(0, 0, 1, 0), tile(1, 0, 1, 1)] {
    let invalid = Ok(empty.plan_raw_region(select_raw(0, 0), bad)) catch {
      e => Err(e)
    }
    assert_true(invalid is Err(Invalid(_)))
  }
}

///|
/// The first three metadata prefixes were generated and validated using
/// KTX-Software 4.4.2, with 13x9 --raw single-level inputs. The last uses the
/// 16x8 reference UASTC sample from the repository's standards check.
test "regions retain the on-disk block bytes of non-square ASTC, ETC2, EAC and raw UASTC" {
  let samples : Array[(String, UInt64, TexelRect, UInt64, UInt64, UInt64)] = [
    (
      "q0tUWCAyMLsNChoKnwAAAAEAAAANAAAACQAAAAAAAAAAAAAAAQAAAAEAAAAAAAAAaAAAACwAAACUAAAAMAAAAAAAAAAAAAAAAAAAAAAAAADQAAAAAAAAAJAAAAAAAAAAkAAAAAAAAAAsAAAAAAAAAAIAKACiAQEABAMAABAAAAAAAAAAAAB/AAAAAAAAAAAA/////ywAAABLVFh3cml0ZXIAa3R4IGNyZWF0ZSB2NC40LjIgLyBsaWJrdHggdjQuNC4yAA==",
      352,
      tile(5, 4, 8, 5),
      272,
      320,
      32,
    ),
    (
      "q0tUWCAyMLsNChoKkwAAAAEAAAANAAAACQAAAAAAAAAAAAAAAQAAAAEAAAAAAAAAaAAAACwAAACUAAAAMAAAAAAAAAAAAAAAAAAAAAAAAADIAAAAAAAAAGAAAAAAAAAAYAAAAAAAAAAsAAAAAAAAAAIAKAChAQEAAwMAAAgAAAAAAAAAAAA/AgAAAAAAAAAA/////ywAAABLVFh3cml0ZXIAa3R4IGNyZWF0ZSB2NC40LjIgLyBsaWJrdHggdjQuNC4yAA==",
      296,
      tile(8, 4, 5, 5),
      248,
      280,
      16,
    ),
    (
      "q0tUWCAyMLsNChoKmwAAAAEAAAANAAAACQAAAAAAAAAAAAAAAQAAAAEAAAAAAAAAaAAAADwAAACkAAAAMAAAAAAAAAAAAAAAAAAAAAAAAADgAAAAAAAAAMAAAAAAAAAAwAAAAAAAAAA8AAAAAAAAAAIAOAChAQEAAwMAABAAAAAAAAAAAAA/AAAAAAAAAAAA/////0AAPwEAAAAAAAAAAP////8sAAAAS1RYd3JpdGVyAGt0eCBjcmVhdGUgdjQuNC4yIC8gbGlia3R4IHY0LjQuMgA=",
      416,
      tile(8, 4, 5, 5),
      320,
      384,
      32,
    ),
    (
      "q0tUWCAyMLsNChoKAAAAAAEAAAAQAAAACAAAAAAAAAAAAAAAAQAAAAMAAAAAAAAAmAAAACwAAADEAAAAVAAAAAAAAAAAAAAAAAAAAAAAAABQAQAAAAAAAIAAAAAAAAAAgAAAAAAAAAAwAQAAAAAAACAAAAAAAAAAIAAAAAAAAAAgAQAAAAAAABAAAAAAAAAAEAAAAAAAAAAsAAAAAAAAAAIAKACmAQEAAwMAABAAAAAAAAAAAAB/AwAAAAAAAAAA/////ywAAABLVFh3cml0ZXIAa3R4IGNyZWF0ZSB2NC40LjIgLyBsaWJrdHggdjQuNC4yAB4AAABLVFh3cml0ZXJTY1BhcmFtcwAtLXRocmVhZHMgMQAAAA==",
      464,
      tile(4, 0, 8, 8),
      352,
      416,
      32,
    ),
  ]
  for sample in samples {
    let (source, size, rect, offset_a, offset_b, length) = sample
    let plan = open_prefix(@base64.decode(source), size).plan_raw_region(
      select_raw(0, 0),
      rect,
    )
    assert_eq(plan.block_rows, 2UL)
    assert_eq(plan.row_bytes, length)
    assert_eq(plan.requests, [
      { offset: offset_a, length, },
      { offset: offset_b, length, },
    ])
  }
}
