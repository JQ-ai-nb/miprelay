///|
fn run() -> Unit raise {
  let base = b"\xff\x00\x00\xff\x00\xff\x00\xff\x00\x00\xff\xff\xff\xff\xff\xff"
  let preview = b"\x80\x80\x80\xff"
  let texture = @miprelay.write_rgba8(2, 2, [base, preview], srgb=true)
  let compressed = @transform.rebuild(texture, encoding=Zlib(6))

  // A caller first opens the header and index, then reads only the chosen mip.
  let header = @standard.read_header(
    compressed[:80],
    compressed.length().to_uint64(),
  )
  let index = @standard.open_prefix(
    compressed[:header.prelude_size],
    compressed.length().to_uint64(),
  )
  let chosen = index.level(1)
  let from = chosen.span.offset.to_int()
  let encoded = compressed[from:from + chosen.span.length.to_int()]
  let pixels = @transform.decode_mip(index, 1, encoded, output_limit=4)
  assert_eq(pixels, preview)

  let thumbnail = @transform.rebuild(compressed, first=1, count=1, encoding=Raw)
  let output = @standard.open_bytes(thumbnail)
  assert_eq(output.header.width, 1U)
  assert_eq(output.header.height, 1U)
  assert_eq(output.header.scheme, 0U)
  let mip = output.level(0)
  let start = mip.span.offset.to_int()
  assert_eq(
    thumbnail[start:start + mip.span.length.to_int()].to_owned(),
    preview,
  )
  println(
    "MipRelay: read one ZLIB mip and verified the 1x1 Raw thumbnail (4 bytes)",
  )
}

///|
fn main {
  run() catch {
    error => abort(@debug.to_string(error))
  }
}
