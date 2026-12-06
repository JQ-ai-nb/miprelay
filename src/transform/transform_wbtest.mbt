///|
test "ZLIB mip decoding checks the exact declared size and checksum" {
  let zlib = b"\x78\x9c\x63\x64\x62\x66\x01\x00\x00\x18\x00\x0b"
  let expected = b"\x01\x02\x03\x04"
  assert_eq(inflate_level(3, zlib, 4), expected)
  for size in [3, 5] {
    assert_true(
      try {
        ignore(inflate_level(3, zlib, size))
        false
      } catch {
        _ => true
      },
    )
  }
  let changed = b"\x78\x9c\x63\x64\x62\x66\x01\x00\x00\x18\x00\x0c"
  assert_true(
    try {
      ignore(inflate_level(3, changed, 4))
      false
    } catch {
      Codec(_) => true
      _ => false
    },
  )
}

///|
test "basis payloads are not treated as independent raw levels" {
  assert_true(
    try {
      ignore(inflate_level(1, b"\x00", 1))
      false
    } catch {
      Invalid(_) => true
      _ => false
    },
  )
}
