///|
test "block-compressed mip footprints round up both axes" {
  let bc3 = @miprelay.lookup_format(137)
  let layout = bc3.layout(9, 5)
  assert_eq(layout.bytes_per_row, 48)
  assert_eq(layout.block_rows, 2)
  assert_eq(layout.bytes_per_image, 96)
  assert_eq(bc3.layout(1, 1).bytes_per_image, 16)
  let astc = @miprelay.lookup_format(172)
  assert_eq(astc.gpu_format, "astc-8x8-unorm-srgb")
  assert_eq(astc.layout(9, 8).bytes_per_image, 32)
}

///|
test "BC1 RGB cannot be losslessly mapped to WebGPU BC1 RGBA" {
  let result = Ok(@miprelay.lookup_format(131)) catch { err => Err(err) }
  assert_true(result is Err(Unsupported(_)))
}

///|
test "checked image footprints reject size overflow" {
  let half = @miprelay.lookup_format(97)
  let result = Ok(half.layout(0x7fff_ffff, 0x7fff_ffff)) catch {
    err => Err(err)
  }
  assert_true(result is Err(Limit(_)))
}
