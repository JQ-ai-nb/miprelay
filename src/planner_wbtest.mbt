///|
test "a low budget coalesces the two smallest mips and stops at the base" {
  let texture = open_bytes(sample_rgba())
  let preview = texture.plan_batch(2, 20, 20, 20)
  assert_eq(preview.requests.length(), 1)
  assert_eq(preview.requests[0].mips, [2, 1])
  assert_eq(preview.requests[0].span, { offset: 292, length: 20, })
  assert_eq(preview.next_mip, 0)
  let blocked = texture.plan_batch(preview.next_mip, 63, 64, 64)
  assert_eq(blocked.requests.length(), 0)
  assert_eq(blocked.next_mip, 0)
  let rest = texture.plan_batch(blocked.next_mip, 64, 64, 64)
  assert_eq(rest.requests[0].mips, [0])
  assert_eq(rest.next_mip, -1)
}

///|
test "the request cap splits a batch without exceeding the decoded cap" {
  let texture = open_bytes(sample_rgba())
  let preview = texture.plan_batch(2, 84, 20, 16)
  assert_eq(preview.requests.length(), 2)
  assert_eq(preview.requests[0].mips, [2])
  assert_eq(preview.requests[1].mips, [1])
  assert_eq(preview.wire_bytes, 20)
  assert_eq(preview.decoded_bytes, 20)
}

///|
test "a Zstd level is rejected by the decoded budget independently of its wire size" {
  let texture = open_bytes(sample_zstd())
  let preview = texture.plan_batch(2, 51, 20, 100)
  assert_eq(preview.next_mip, 0)
  assert_eq(preview.decoded_bytes, 20)
  assert_eq(preview.wire_bytes, 32)
}

///|
test "single decoded buffer limit permits multi-mip batches and preserves the next cursor" {
  let texture = open_bytes(sample_zstd())
  let batch = texture.plan_batch(2, 200, 200, 200, max_decoded_level=16)
  assert_eq(batch.requests[0].mips, [2, 1])
  assert_eq(batch.next_mip, 0)
  assert_eq(batch.decoded_bytes, 20)
  let blocked = texture.plan_batch(0, 200, 200, 200, max_decoded_level=63)
  assert_eq(blocked.requests.length(), 0)
  assert_eq(blocked.next_mip, 0)
  let allowed = texture.plan_batch(0, 200, 200, 200, max_decoded_level=64)
  assert_eq(allowed.next_mip, -1)
}
