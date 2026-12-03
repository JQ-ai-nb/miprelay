///|
fn header_sample() -> Array[Byte] {
  // A two-level, 4 x 4 RGBA8 texture. The probe never needs its texels.
  b"\xabKTX 20\xbb\r\n\x1a\n\x25\x00\x00\x00\x01\x00\x00\x00\x04\x00\x00\x00\x04\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x01\x00\x00\x00\x02\x00\x00\x00\x00\x00\x00\x00\x80\x00\x00\x00\x5c\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00".to_array()
}

///|
test "only the fixed header is needed to find the prefix" {
  let header = read_header(Bytes::from_array(header_sample()), 300UL)
  assert_eq(header.prelude_size, 220)
  assert_eq(header.levels, 2)
  assert_eq(header.faces, 1)
  assert_eq(header.compression, Raw)
}

///|
test "probe rejects a truncated DFD and a prefix exceeding budget" {
  let bytes = Bytes::from_array(header_sample())
  assert_true(
    (Ok(read_header(bytes, 216UL)) catch { err => Err(err) })
    is Err(Truncated(_)),
  )
  assert_true(
    (Ok(read_header(bytes, 300UL, metadata_limit=219)) catch {
      err => Err(err)
    })
    is Err(Limit(_)),
  )
}

///|
test "probe rejects a nonsquare cube and impossible mip count" {
  let bytes = header_sample()
  bytes[36] = 6
  bytes[24] = 2
  assert_true(
    (Ok(read_header(Bytes::from_array(bytes), 300UL)) catch { err => Err(err) })
    is Err(Invalid(_)),
  )
  bytes[36] = 1
  bytes[40] = 4
  assert_true(
    (Ok(read_header(Bytes::from_array(bytes), 300UL)) catch { err => Err(err) })
    is Err(Invalid(_)),
  )
}
