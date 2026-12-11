///|
// Produced and validated by Khronos KTX-Software v4.4.2 using:
// ktx create --raw --format R8_UNORM --width 7 --height 3 --levels 3 base mid tiny out.ktx2
// The three inputs are the 21 ASCII letters a..u, "MID", and "!".
// Physical ranges (smallest first) are [244,245), [248,251), [252,273).
fn padded_r8_pyramid() -> Bytes {
  b"\xabKTX 20\xbb\x0d\x0a\x1a\x0a\x09\x00\x00\x00\x01\x00\x00\x00\x07\x00\x00\x00\x03\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x01\x00\x00\x00\x03\x00\x00\x00\x00\x00\x00\x00\x98\x00\x00\x00,\x00\x00\x00\xc4\x00\x00\x000\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\xfc\x00\x00\x00\x00\x00\x00\x00\x15\x00\x00\x00\x00\x00\x00\x00\x15\x00\x00\x00\x00\x00\x00\x00\xf8\x00\x00\x00\x00\x00\x00\x00\x03\x00\x00\x00\x00\x00\x00\x00\x03\x00\x00\x00\x00\x00\x00\x00\xf4\x00\x00\x00\x00\x00\x00\x00\x01\x00\x00\x00\x00\x00\x00\x00\x01\x00\x00\x00\x00\x00\x00\x00,\x00\x00\x00\x00\x00\x00\x00\x02\x00(\x00\x01\x01\x01\x00\x00\x00\x00\x00\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x07\x00\x00\x00\x00\x00\x00\x00\x00\x00\xff\x00\x00\x00,\x00\x00\x00KTXwriter\x00ktx create v4.4.2 / libktx v4.4.2\x00!\x00\x00\x00MID\x00abcdefghijklmnopqrstu"
}

///|
test "planner charges three padding bytes only when fetching them in a shared request" {
  let source = padded_r8_pyramid()
  let texture = open_prefix(source[:244], 273UL)
  // Each tuple supplies (wire budget, request cap, allowed gap, expected merge).
  // Both payloads fit in four bytes; fetching them together needs seven.
  let cases : Array[(UInt64, UInt64, UInt64, Bool)] = [
    (4, 7, 3, false),
    (6, 7, 3, false),
    (7, 6, 3, false),
    (7, 7, 2, false),
    (7, 7, 3, true),
  ]
  for item in cases {
    let (wire, request, gap, merged) = item
    let batch = texture.plan_batch(2, wire, 4, request, merge_gap=gap)
    assert_eq(batch.next_mip, 0)
    assert_eq(batch.decoded_bytes, 4)
    if merged {
      assert_eq(batch.requests.length(), 1)
      assert_eq(batch.requests[0].mips, [2, 1])
      let range = batch.requests[0].span
      assert_eq(batch.wire_bytes, 7)
      assert_eq(range.offset, 244)
      let response = source[range.offset.to_int():range.end().to_int()]
      assert_eq(response, b"!\x00\x00\x00MID"[:])
    } else {
      assert_eq(batch.requests.length(), 2)
      assert_eq(batch.wire_bytes, 4)
      assert_eq(batch.requests[0].span, { offset: 244, length: 1, })
      assert_eq(batch.requests[1].span, { offset: 248, length: 3, })
      assert_eq(batch.requests[0].mips, [2])
      assert_eq(batch.requests[1].mips, [1])
    }
  }
}

///|
test "Zstd planner matches a four-row footprint table across budget boundaries" {
  let source = sample_zstd()
  let texture = open_prefix(source[:324], source.length().to_uint64())
  // Independent costs of 0..3 levels, smallest first. Frames on disk are
  // contiguous and measure 13,19,19 bytes. Decoded RGBA8 sizes are 4,16,64.
  let totals : Array[(UInt64, UInt64, UInt64, UInt64)] = [
    (0, 0, 0, 0),
    (13, 4, 13, 4),
    (32, 20, 19, 16),
    (51, 84, 19, 64),
  ]
  let wire_cases : Array[UInt64] = [0, 12, 13, 31, 32, 50, 51]
  let decoded_cases : Array[UInt64] = [0, 3, 4, 19, 20, 83, 84]
  let request_cases : Array[UInt64] = [0, 12, 13, 18, 19, 31, 32, 50, 51]
  let buffer_cases : Array[UInt64] = [0, 3, 4, 15, 16, 63, 64]
  let frame_bytes : Array[UInt64] = [19, 19, 13]
  for wire in wire_cases {
    for decoded in decoded_cases {
      for request in request_cases {
        for buffer in buffer_cases {
          let mut count = 0
          for n in 1..<totals.length() {
            let (w, d, r, b) = totals[n]
            if w <= wire && d <= decoded && r <= request && b <= buffer {
              count = n
            }
          }
          let plan = texture.plan_batch(
            2,
            wire,
            decoded,
            request,
            max_decoded_level=buffer,
          )
          let (want_wire, want_decoded, _, _) = totals[count]
          if plan.next_mip != 2 - count ||
            plan.wire_bytes != want_wire ||
            plan.decoded_bytes != want_decoded {
            fail(
              "budgets wire=\{wire}, decoded=\{decoded}, request=\{request}, buffer=\{buffer}: expected \{count} levels",
            )
          }
          let mut at = 324UL
          let mut next = 2
          for read in plan.requests {
            assert_eq(read.span.offset, at)
            assert_true(read.mips.length() > 0 && read.span.length <= request)
            let mut encoded = 0UL
            for mip in read.mips {
              assert_eq(mip, next)
              encoded += frame_bytes[mip]
              next -= 1
            }
            assert_eq(read.span.length, encoded)
            at += read.span.length
          }
          assert_eq(next, plan.next_mip)
          assert_eq(at, 324UL + want_wire)
        }
      }
    }
  }
}

///|
test "a caller can retry a blocked cursor and reconstruct the three original mip payloads" {
  let source = padded_r8_pyramid()
  let texture = open_prefix(source[:244], 273UL)
  let expected = [b"abcdefghijklmnopqrstu", b"MID", b"!"]
  let offsets = [252, 248, 244]
  let received : Array[Bytes] = []
  let mut cursor = 2
  // The first response was lost. Keeping the original cursor must replan the same bytes.
  let lost = texture.plan_batch(cursor, 1, 1, 1)
  assert_eq(lost.next_mip, 1)
  let stages : Array[(UInt64, UInt64, Int32)] = [
    (1, 1, 1),
    (3, 2, 1),
    (25, 24, -1),
  ]
  for stage in stages {
    let (wire, decoded, after) = stage
    let batch = texture.plan_batch(cursor, wire, decoded, 25)
    assert_eq(batch.next_mip, after)
    if cursor == 2 {
      assert_eq(batch.requests[0].span, lost.requests[0].span)
      assert_eq(batch.requests[0].mips, lost.requests[0].mips)
    }
    for read in batch.requests {
      let response = source[read.span.offset.to_int():read.span.end().to_int()]
      for mip in read.mips {
        let start = offsets[mip] - read.span.offset.to_int()
        let n = expected[mip].length()
        let payload = texture.decode_level(
          mip,
          response[start:start + n],
          output_limit=n,
        )
        received.push(payload)
      }
    }
    cursor = batch.next_mip
  }
  assert_eq(received, [b"!", b"MID", b"abcdefghijklmnopqrstu"])
  let finished = texture.plan_batch(cursor, 0, 0, 0)
  assert_eq(finished.next_mip, -1)
  assert_eq(finished.requests.length(), 0)
  assert_eq(finished.wire_bytes, 0)
  assert_eq(finished.decoded_bytes, 0)
}
