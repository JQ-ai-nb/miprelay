///|
test "write an sRGB 2D array and retrieve an individual layer" {
  let pixels = Bytes::from_array(Array::makei(32, i => i.to_byte()))
  let file = write_rgba8(2, 2, [pixels], srgb=true, array_layers=2)
  let texture = open_bytes(file)
  assert_eq(texture.header.layers, 2)
  assert_true(texture.header.is_array)
  assert_eq(texture.format.gpu_format, "rgba8unorm-srgb")
  assert_eq(texture.color.transfer, 2)
  let view = texture.image_in_file(0, 1, 0)
  assert_eq(view.length, 16)
  assert_eq(file[view.offset.to_int():view.end().to_int()], pixels[16:])
}

///|
test "repack an independent KTX2 mip band and preserve its decoded pixels" {
  let source = sample_zstd()
  let rewritten = repack(source, first_mip=1, keep_levels=1)
  let result = open_bytes(rewritten)
  assert_eq(result.header.width, 2)
  assert_eq(result.header.height, 2)
  assert_eq(result.header.levels, 1)
  assert_eq(result.header.compression, Raw)
  assert_eq(result.metadata("KTXwriter"), Some(b"MipRelay\x00"))
  assert_eq(result.metadata("KTXwriterScParams"), None)
  let span = result.level(0).span
  assert_eq(
    rewritten[span.offset.to_int():span.end().to_int()],
    b"\x60\x99\xe0\xff\x60\x99\xe0\xff\x60\x99\xe0\xff\x60\x99\xe0\xff"[:],
  )
}

///|
test "writer creates independent checksummed Zstd mip frames" {
  let file = write_rgba8(
    2,
    2,
    [
      b"\x00\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\x0b\x0c\x0d\x0e\x0f", b"\x01\x02\x03\x04",
    ],
    compression=Zstd,
  )
  let texture = open_bytes(file)
  let span = texture.level(1).span
  assert_eq(
    texture.decode_level(1, file[span.offset.to_int():span.end().to_int()]),
    b"\x01\x02\x03\x04",
  )
}

///|
test "reject incomplete layer payloads and file output over budget" {
  let incomplete = Ok(write_rgba8(1, 1, [b"\x00\x00\x00\x00"], array_layers=2)) catch {
    err => Err(err)
  }
  assert_true(incomplete is Err(Invalid(_)))
  let limited = Ok(write_rgba8(1, 1, [b"\x00\x00\x00\x00"], file_limit=100)) catch {
    err => Err(err)
  }
  assert_true(limited is Err(Limit(_)))
}
