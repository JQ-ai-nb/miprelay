///|
fn select_raw(
  mip : Int32,
  layer : UInt32,
  face~ : UInt32 = 0,
  depth~ : UInt32 = 0,
) -> SubresourceKey {
  { mip, layer, face, depth_block: depth, }
}

///|
/// Actual Khronos R8 1D array fixture. Physical mip order is 2, 1, 0.
/// Layer ranges are listed explicitly so the oracle never uses subresource_span.
test "sparse raw requests recover any subset in caller order with no excess bytes" {
  let c = open_prefix(@base64.decode(array_prefix), 274)
  let keys = [
    select_raw(2, 0),
    select_raw(2, 1),
    select_raw(1, 0),
    select_raw(1, 1),
    select_raw(0, 0),
    select_raw(0, 1),
  ]
  let offsets = [244, 246, 248, 252, 256, 265]
  let sizes = [2, 2, 4, 4, 9, 9]
  for mask in 0..<64 {
    let input : Array[SubresourceKey] = []
    let wanted : Array[Int32] = []
    let wanted_file = Array::make(274, false)
    // Deliberately shuffle physical order and repeat one layer when included.
    for k in [5, 1, 3, 0, 4, 1, 2] {
      if (mask & (1 << k)) != 0 {
        input.push(keys[k])
        wanted.push(k)
        for i in offsets[k]..<(offsets[k] + sizes[k]) {
          wanted_file[i] = true
        }
      }
    }
    for cap in [9, 10, 13, 18, 30] {
      let plan = c.plan_raw_reads(input, max_request_bytes=cap.to_uint64())
      assert_eq(plan.slices.length(), wanted.length())
      let actual_file = Array::make(274, false)
      let mut prior_end = 0
      for request in plan.requests {
        let at = request.offset.to_int()
        let size = request.length.to_int()
        assert_true(at >= prior_end && size > 0 && size <= cap)
        prior_end = at + size
        for i in at..<prior_end {
          actual_file[i] = true
        }
      }
      assert_eq(actual_file, wanted_file)
      for i, k in wanted {
        let piece = plan.slices[i]
        let request = plan.requests[piece.request]
        assert_eq(request.offset + piece.offset, offsets[k].to_uint64())
        assert_eq(piece.length, sizes[k].to_uint64())
        assert_true(piece.offset + piece.length <= request.length)
      }
    }
  }
  // All six contiguous selections become a single read. With a cap of 18,
  // the first four occupy 12 bytes and the next two occupy 18.
  assert_eq(c.plan_raw_reads(keys).requests, [{ offset: 244, length: 30, }])
  assert_eq(c.plan_raw_reads(keys, max_request_bytes=18).requests, [
    { offset: 244, length: 12, },
    { offset: 256, length: 18, },
  ])
}

///|
test "mip alignment padding is never included even when both sides are selected" {
  let c = open_prefix(@base64.decode(rgb8_prefix), 621)
  let plan = c.plan_raw_reads([
    select_raw(0, 0),
    select_raw(2, 0),
    select_raw(1, 0),
  ])
  assert_eq(plan.requests, [
    { offset: 276, length: 9, },
    { offset: 288, length: 54, },
    { offset: 348, length: 273, },
  ])
  assert_eq(plan.slices, [
    { request: 2, offset: 0, length: 273, },
    { request: 0, offset: 0, length: 9, },
    { request: 1, offset: 0, length: 54, },
  ])
}

///|
test "sparse planning keeps exact offsets beyond JavaScript safe integers" {
  let prefix = @base64.decode(array_prefix).to_array()
  overwrite_le(prefix, 20, 4_294_967_295, 4)
  overwrite_le(prefix, 32, 4_194_307, 4)
  // Metadata for width 2^32-1 and 4,194,307 layers. No payload is resident.
  for
    record in [
      (80, 13_510_808_537_399_540UL, 18_014_411_390_189_565UL),
      (104, 4_503_602_844_401_908UL, 9_007_205_692_997_629UL),
      (128, 244UL, 4_503_602_844_401_661UL),
    ] {
    let (p, offset, size) = record
    overwrite_le(prefix, p, offset, 8)
    overwrite_le(prefix, p + 8, size, 8)
    overwrite_le(prefix, p + 16, size, 8)
  }
  let c = open_prefix(Bytes::from_array(prefix), 31_525_219_927_589_105UL)
  let plan = c.plan_raw_reads([
    select_raw(0, 4_194_306),
    select_raw(0, 4_194_305),
  ])
  assert_eq(plan.requests, [
    { offset: 31_525_211_337_654_515UL, length: 8_589_934_590UL, },
  ])
  assert_eq(plan.slices[0], {
    request: 0,
    offset: 4_294_967_295UL,
    length: 4_294_967_295UL,
  })
  assert_eq(plan.slices[1].offset, 0UL)
}

///|
test "raw batching rejects unsupported containers and validates whole input before returning" {
  let c = open_prefix(@base64.decode(array_prefix), 274)
  for
    bad in [
      select_raw(-1, 0),
      select_raw(3, 0),
      select_raw(0, 2),
      select_raw(0, 0, face=1),
      select_raw(0, 0, depth=1),
    ] {
    let result = Ok(c.plan_raw_reads([select_raw(0, 0), bad])) catch {
      e => Err(e)
    }
    assert_true(result is Err(Invalid(_)))
  }
  let zero = Ok(c.plan_raw_reads([], max_request_bytes=0)) catch { e => Err(e) }
  assert_true(zero is Err(Invalid(_)))
  let short = Ok(c.plan_raw_reads([select_raw(0, 1)], max_request_bytes=8)) catch {
    e => Err(e)
  }
  assert_true(short is Err(Limit(_)))
  let oversize = Ok(c.plan_raw_reads(Array::make(65_537, select_raw(2, 0)))) catch {
    e => Err(e)
  }
  assert_true(oversize is Err(Limit(_)))
  for variant in [(volume_prefix, 1721UL), (basis_prefix, 811UL)] {
    let compressed = open_prefix(@base64.decode(variant.0), variant.1)
    let result = Ok(compressed.plan_raw_reads([select_raw(0, 0)])) catch {
      e => Err(e)
    }
    assert_true(result is Err(Unsupported(_)))
  }
}

///|
/// Rewrite only the dimensions and index of the reference R8 array. Cubemap
/// faces and volume depth-slices have deliberately different physical strides.
test "cubemap arrays and volume arrays use layer-major physical image order" {
  let cube = @base64.decode(array_prefix).to_array()
  overwrite_le(cube, 20, 8, 4)
  overwrite_le(cube, 24, 8, 4)
  overwrite_le(cube, 36, 6, 4)
  for entry in [(80, 484UL, 768UL), (104, 292UL, 192UL), (128, 244UL, 48UL)] {
    let (p, at, len) = entry
    overwrite_le(cube, p, at, 8)
    overwrite_le(cube, p + 8, len, 8)
    overwrite_le(cube, p + 16, len, 8)
  }
  let c = open_prefix(Bytes::from_array(cube), 1252)
  let plan = c.plan_raw_reads([
    select_raw(1, 1, face=0),
    select_raw(1, 0, face=5),
    select_raw(1, 0, face=1),
    select_raw(1, 1, face=0),
  ])
  // Mip 1 has 16 bytes per face. +X of layer 1 immediately follows -Z of layer 0.
  assert_eq(plan.requests, [
    { offset: 308, length: 16, },
    { offset: 372, length: 32, },
  ])
  assert_eq(plan.slices, [
    { request: 1, offset: 16, length: 16, },
    { request: 1, offset: 0, length: 16, },
    { request: 0, offset: 0, length: 16, },
    { request: 1, offset: 16, length: 16, },
  ])
  let vol = @base64.decode(array_prefix).to_array()
  overwrite_le(vol, 24, 1, 4)
  overwrite_le(vol, 28, 3, 4)
  for entry in [(80, 256UL, 54UL), (104, 248UL, 8UL), (128, 244UL, 4UL)] {
    let (p, at, len) = entry
    overwrite_le(vol, p, at, 8)
    overwrite_le(vol, p + 8, len, 8)
    overwrite_le(vol, p + 16, len, 8)
  }
  let c = open_prefix(Bytes::from_array(vol), 310)
  let plan = c.plan_raw_reads([
    select_raw(0, 1, depth=1),
    select_raw(0, 0, depth=2),
    select_raw(0, 1, depth=0),
  ])
  // Three consecutive depth slices cross from the last slice of layer 0 into layer 1.
  assert_eq(plan.requests, [{ offset: 274, length: 27, }])
  assert_eq(plan.slices, [
    { request: 0, offset: 18, length: 9, },
    { request: 0, offset: 0, length: 9, },
    { request: 0, offset: 9, length: 9, },
  ])
}
