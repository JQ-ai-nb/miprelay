///|
#derive(@debug.Debug)
pub suberror TransformError {
  Invalid(String)
  Limit(String)
  Codec(String)
}

///|
fn align(offset : UInt64, size : UInt64) -> UInt64 {
  offset + (size - offset % size) % size
}

///|
fn section(file : BytesView, span : @standard.Span) -> BytesView {
  file[span.offset.to_int():(span.offset + span.length).to_int()]
}

///|
fn pad(output : @buffer.Buffer, count : UInt64) -> Unit {
  for _ in 0..<count.to_int() {
    output.write_byte(0)
  }
}

///|
fn metadata_size(bytes : BytesView, i : Int32) -> Int32 {
  bytes[i].to_int() |
  (bytes[i + 1].to_int() << 8) |
  (bytes[i + 2].to_int() << 16) |
  (bytes[i + 3].to_int() << 24)
}

///|
fn compare_keys(a : BytesView, b : BytesView) -> Int32 {
  for i in 0..<(if a.length() < b.length() { a.length() } else { b.length() }) {
    if a[i] != b[i] {
      return a[i].to_int() - b[i].to_int()
    }
  }
  a.length() - b.length()
}

///|
fn put_writer(buffer : @buffer.Buffer) -> Unit {
  let entry = b"KTXwriter\x00MipRelay\x00"
  let size = entry.length().to_uint64()
  buffer.write_uint_le(entry.length().reinterpret_as_uint())
  buffer.write_bytesview(entry)
  pad(buffer, align(size, 4UL) - size)
}

///|
fn rewrite_metadata(bytes : BytesView) -> Bytes {
  // The structural reader already checks the complete record and key ordering.
  let result = @buffer.Buffer()
  let mut offset = 0
  let mut inserted = false
  while offset < bytes.length() {
    let length = metadata_size(bytes, offset)
    let mut zero = offset + 4
    while bytes[zero] != 0 {
      zero += 1
    }
    let key = bytes[offset + 4:zero]
    let end = offset + 4 + align(length.to_uint64(), 4UL).to_int()
    let comparison = compare_keys(key, b"KTXwriter")
    if !inserted && comparison >= 0 {
      put_writer(result)
      inserted = true
    }
    if comparison != 0 {
      result.write_bytesview(bytes[offset:end])
    }
    offset = end
  }
  if !inserted {
    put_writer(result)
  }
  result.to_bytes()
}

///|
fn select_global_data(
  file : BytesView,
  texture : @standard.Container,
  first : Int32,
  count : Int32,
) -> Bytes raise TransformError {
  let header = texture.header
  let global = section(file, header.sgd)
  if header.scheme != 1 || (first == 0 && count == header.levels) {
    return global.to_owned()
  }

  // Appendix C lists ImageDesc records in mip-index, layer, face, slice order.
  // Encoded mip payloads are copied verbatim, so offsets within each record
  // remain correct. The global codebooks follow the compacted descriptor table.
  let layers = if header.layer_count == 0 {
    1UL
  } else {
    header.layer_count.to_uint64()
  }
  let faces = header.face_count.to_uint64()
  let mut cursor = 20UL
  let mut start = cursor
  let mut end = cursor
  for mip in 0..<header.levels {
    if mip == first {
      start = cursor
    }
    let shift = header.depth >> mip
    let depth = if shift == 0 { 1UL } else { shift.to_uint64() }
    if cursor > global.length().to_uint64() ||
      layers * faces > (global.length().to_uint64() - cursor) / 20UL / depth {
      raise Invalid("BasisLZ descriptor table is too short")
    }
    cursor += layers * faces * depth * 20UL
    if mip + 1 == first + count {
      end = cursor
    }
  }
  let result = @buffer.Buffer()
  result.write_bytesview(global[:20])
  result.write_bytesview(global[start.to_int():end.to_int()])
  result.write_bytesview(global[cursor.to_int():])
  result.to_bytes()
}

///|
/// Rebuild the index for a contiguous mip interval, retaining the texel
/// encoding, DFD, application metadata and (if needed) BasisLZ codebooks.
pub fn rebuild(
  file : BytesView,
  first~ : Int32 = 0,
  count? : Int32,
  byte_limit~ : Int32 = 128 * 1024 * 1024,
) -> Bytes raise TransformError {
  let texture = @standard.open_bytes(file) catch {
    error => raise Invalid(@debug.to_string(error))
  }
  let h = texture.header
  guard first >= 0 && first < h.levels else {
    raise Invalid("first mip index is outside the file")
  }
  let remaining = h.levels - first
  let count = count.unwrap_or(remaining)
  guard count > 0 && count <= remaining else {
    raise Invalid("requested mip interval is outside the file")
  }
  guard byte_limit > 0 && file.length() <= byte_limit else {
    raise Limit("container exceeds the rewrite byte limit")
  }
  let selected : Array[@standard.Level] = []
  for i in first..<(first + count) {
    selected.push(
      texture.level(i) catch {
        error => raise Invalid(@debug.to_string(error))
      },
    )
  }
  let dfd = section(file, h.dfd)
  let kvd = rewrite_metadata(section(file, h.kvd))
  let sgd = select_global_data(file, texture, first, count)
  let dfd_start = 80UL + 24UL * count.to_uint64()
  let kvd_start = dfd_start + dfd.length().to_uint64()
  let kvd_end = kvd_start + kvd.length().to_uint64()
  let sgd_start = if sgd.length() == 0 { 0UL } else { align(kvd_end, 8UL) }
  let prelude_end = if sgd_start == 0UL {
    kvd_end
  } else {
    sgd_start + sgd.length().to_uint64()
  }
  let offsets = Array::make(count, 0UL)
  let mut cursor = prelude_end
  for i = count - 1; i >= 0; i = i - 1 {
    offsets[i] = align(cursor, texture.level_alignment)
    cursor = offsets[i] + selected[i].span.length
    if cursor > byte_limit.to_uint64() {
      raise Limit("rebuilt file exceeds the rewrite byte limit")
    }
  }

  let out = @buffer.Buffer(capacity=cursor.to_int())
  out.write_bytesview(file[:20])
  out.write_uint_le(selected[0].width)
  out.write_uint_le(if h.height == 0 { 0 } else { selected[0].height })
  out.write_uint_le(if h.depth == 0 { 0 } else { selected[0].depth })
  out.write_uint_le(h.layer_count)
  out.write_uint_le(h.face_count)
  out.write_uint_le(
    if h.declared_level_count == 0 {
      0
    } else {
      count.reinterpret_as_uint()
    },
  )
  out.write_uint_le(h.scheme)
  out.write_uint_le(dfd_start.to_uint())
  out.write_uint_le(dfd.length().reinterpret_as_uint())
  out.write_uint_le(kvd_start.to_uint())
  out.write_uint_le(kvd.length().reinterpret_as_uint())
  out.write_uint64_le(sgd_start)
  out.write_uint64_le(sgd.length().to_uint64())
  for i in 0..<count {
    out.write_uint64_le(offsets[i])
    out.write_uint64_le(selected[i].span.length)
    out.write_uint64_le(selected[i].decoded_bytes)
  }
  out.write_bytesview(dfd)
  out.write_bytesview(kvd)
  if sgd_start != 0UL {
    pad(out, sgd_start - kvd_end)
    out.write_bytesview(sgd)
  }
  let mut end = prelude_end
  for i = count - 1; i >= 0; i = i - 1 {
    let span = selected[i].span
    pad(out, offsets[i] - end)
    out.write_bytesview(section(file, span))
    end = offsets[i] + span.length
  }
  out.to_bytes()
}

///|
/// Decode a single mip whose encoding has independent levels. The caller
/// supplies the validated index size and enforces its allocation budget.
pub fn inflate_level(
  scheme : UInt32,
  encoded : BytesView,
  decoded_bytes : Int32,
) -> Bytes raise TransformError {
  guard decoded_bytes > 0 else {
    raise Invalid("expected decoded length is zero")
  }
  if scheme == 0 && encoded.length() != decoded_bytes {
    raise Invalid("raw level byte count differs from its index")
  }
  let bytes = match scheme {
    0 => encoded.to_owned()
    2 =>
      @zstd.decompress(encoded, max_output=decoded_bytes, max_window_bits=26) catch {
        error => raise Codec(@debug.to_string(error))
      }
    3 =>
      @zlib.decompress(encoded, max_output=decoded_bytes) catch {
        error => raise Codec(@debug.to_string(error))
      }
    _ => raise Invalid("this level needs a format-specific transcoder")
  }
  guard bytes.length() == decoded_bytes else {
    raise Invalid("decoded level byte count differs from its index")
  }
  bytes
}
