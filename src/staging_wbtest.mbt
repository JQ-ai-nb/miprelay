///|
test "mapped allocation accounts for the last live byte and final four-byte alignment" {
  let fmt = lookup_format(9)
  let plan = fmt.staging_layout(3, 3, images=2, byte_limit=1284)
  assert_eq(plan.bytes_per_row, 256)
  assert_eq(plan.rows_per_image, 3)
  assert_eq(plan.tight_bytes, 18)
  assert_eq(plan.required_bytes, 1283)
  assert_eq(plan.buffer_bytes, 1284)
  let packed = plan.pack(b"abcdefghijklmnopqr")
  for row in 0..<6 {
    let at = row * 256
    assert_eq(packed[at:at + 3], b"abcdefghijklmnopqr"[3 * row:3 * row + 3])
    let end = if row == 5 { 1284 } else { at + 256 }
    for j in (at + 3)..<end {
      assert_eq(packed[j], b'\x00')
    }
  }
  let denied = Ok(fmt.staging_layout(3, 3, images=2, byte_limit=1283)) catch {
    e => Err(e)
  }
  assert_true(denied is Err(Limit(_)))
  let padded = Array::makei(1290, i => {
    if i % 256 < 3 && i < 1283 {
      packed[i]
    } else {
      b'\xff'
    }
  })
  let readback = Bytes::from_array(padded)
  assert_eq(plan.unpack(readback[:1283]), b"abcdefghijklmnopqr")
  assert_eq(plan.unpack(readback), b"abcdefghijklmnopqr")
}

///|
test "odd BC3 dimensions copy entire physical edge blocks without expanding texels" {
  // A 5x9 mip contains a 2x3 grid of independently encoded 16-byte blocks.
  let plan = lookup_format(137).staging_layout(5, 9, images=2)
  assert_eq(plan.tight_row_bytes, 32)
  assert_eq(plan.rows_per_image, 3)
  assert_eq(plan.required_bytes, 1312)
  let src = Bytes::from_array(Array::makei(192, i => i.to_byte()))
  let packed = plan.pack(src)
  for row in 0..<6 {
    assert_eq(packed[row * 256:row * 256 + 32], src[row * 32:row * 32 + 32])
  }
  assert_eq(plan.unpack(packed), src)
}

///|
test "aligned transfer rows and single-row mips preserve shifted input views" {
  let source = Bytes::from_array(Array::makei(1026, i => (i % 251).to_byte()))
  let aligned = lookup_format(37).staging_layout(
    64,
    2,
    images=2,
    byte_limit=1024,
  )
  assert_eq(aligned.bytes_per_row, 256)
  assert_eq(aligned.buffer_bytes, 1024)
  assert_eq(aligned.pack(source[1:1025]), source[1:1025].to_owned())
  assert_eq(aligned.unpack(source[1:1025]), source[1:1025].to_owned())
  let lone = lookup_format(9).staging_layout(1, 1, byte_limit=4)
  assert_eq(lone.pack(b"!"), b"!\x00\x00\x00")
  assert_eq(lone.unpack(b"x!yz"[1:2]), b"!")
}

///|
test "reject invalid copy dimensions, explosive products and truncated data" {
  let fmt = lookup_format(97)
  for dimensions in [(0, 1, 1), (1, 0, 1), (1, 1, 0)] {
    let (w, h, n) = dimensions
    let r = Ok(fmt.staging_layout(w, h, images=n)) catch { e => Err(e) }
    assert_true(r is Err(Invalid(_)))
  }
  for dimensions in [(0x7fff_ffff, 1, 1), (1, 0x7fff_ffff, 0x7fff_ffff)] {
    let (w, h, n) = dimensions
    let r = Ok(fmt.staging_layout(w, h, images=n)) catch { e => Err(e) }
    assert_true(r is Err(Limit(_)))
  }
  let plan = fmt.staging_layout(1, 2)
  let short_input = Ok(plan.pack(b"12345678")) catch { e => Err(e) }
  let short_output = Ok(plan.unpack(b"12345678")) catch { e => Err(e) }
  assert_true(short_input is Err(Invalid(_)))
  assert_true(short_output is Err(Truncated(_)))
}
