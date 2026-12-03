///|
priv struct WriteSettings {
  format : Format
  width : Int32
  height : Int32
  array_layers : Int32
  faces : Int32
  dfd : Bytes
  kvd : Bytes
  compression : Supercompression
  mip_generation : Bool
}

///|
fn write_zeros(buffer : @buffer.Buffer, count : Int32) -> Unit {
  for _ in 0..<count {
    buffer.write_byte(0)
  }
}

///|
fn rgba_dfd(srgb : Bool) -> Bytes {
  let dfd = @buffer.Buffer()
  dfd.write_uint_le(92)
  dfd.write_uint_le(0)
  dfd.write_uint16_le(2)
  dfd.write_uint16_le(88)
  dfd.write_bytesview(b"\x01\x01")
  dfd.write_byte(if srgb { 2 } else { 1 })
  dfd.write_byte(0)
  dfd.write_uint_le(0)
  dfd.write_uint_le(4)
  dfd.write_uint_le(0)
  for channel in 0..<4 {
    dfd.write_uint16_le((8 * channel).to_uint16())
    dfd.write_byte(7)
    dfd.write_byte(
      match channel {
        3 if srgb => 31
        3 => 15
        _ => channel.to_byte()
      },
    )
    dfd.write_uint_le(0)
    dfd.write_uint_le(0)
    dfd.write_uint_le(255)
  }
  dfd.to_bytes()
}

///|
fn compare_utf8(a : BytesView, b : BytesView) -> Int32 {
  let common = @cmp.minimum(a.length(), b.length())
  for i = 0; i < common; i = i + 1 {
    if a[i] != b[i] {
      return a[i].to_int() - b[i].to_int()
    }
  }
  a.length() - b.length()
}

///|
fn write_metadata(old : Map[String, Bytes], scheme : Supercompression) -> Bytes {
  // Keep application metadata but identify the writer and actual scheme.
  let pairs = old
    .iter()
    .filter(kv => {
      let (key, _) = kv
      key != "KTXwriter" && key != "KTXwriterScParams"
    })
    .map(kv => {
      let (key, value) = kv
      (@utf8.encode(key), value)
    })
    .to_array()
  pairs.push((b"KTXwriter", b"MipRelay\x00"))
  if scheme == Zstd {
    pairs.push((b"KTXwriterScParams", b"--zstd 3\x00"))
  }
  pairs.sort_by((a, b) => compare_utf8(a.0, b.0))
  let kvd = @buffer.Buffer()
  for pair in pairs {
    let (key, value) = pair
    let length = key.length() + 1 + value.length()
    kvd.write_uint_le(length.reinterpret_as_uint())
    kvd.write_bytesview(key)
    kvd.write_byte(0)
    kvd.write_bytesview(value)
    write_zeros(kvd, padding(length.to_uint64(), 4).to_int())
  }
  kvd.to_bytes()
}

///|
fn pack(
  settings : WriteSettings,
  count : Int32,
  read_level : (Int32) -> Bytes raise TextureError,
  file_limit : Int32,
) -> Bytes raise TextureError {
  let {
    format,
    width,
    height,
    array_layers,
    faces,
    dfd,
    kvd,
    compression,
    mip_generation,
  } = settings
  if width < 1 ||
    height < 1 ||
    array_layers < 0 ||
    !(faces == 1 || (faces == 6 && width == height)) ||
    count < 1 ||
    count > mip_capacity(width, height) {
    raise Invalid("invalid output texture dimensions or mip count")
  }
  let dfd_start = header_size + 24 * count
  let kvd_start = dfd_start + dfd.length()
  let prelude_end = kvd_start + kvd.length()
  if file_limit < prelude_end {
    raise Limit("file output budget")
  }
  let alignment = if compression == Raw {
    @cmp.maximum(4, format.bytes_per_block).to_uint64()
  } else {
    1UL
  }
  let payloads = Array::make(count, b"")
  let spans = Array::make(count, { offset: 0UL, length: 0UL, })
  let sizes = Array::make(count, 0UL)
  let mut cursor = prelude_end.to_uint64()
  let images = @cmp.maximum(array_layers, 1).to_uint64() * faces.to_uint64()
  for i = count - 1; i >= 0; i = i - 1 {
    let layout = format.layout(
      @cmp.maximum(1, width >> i),
      @cmp.maximum(1, height >> i),
    )
    let expected = mul_size(layout.bytes_per_image, images)
    let data = read_level(i)
    if data.length().to_uint64() != expected {
      raise Invalid("wrong output payload length for mip \{i}")
    }
    let encoded = match compression {
      Raw => data
      Zstd if expected <= 64UL * 1024UL * 1024UL =>
        @zstd.compress(data, level=3, checksum=true)
      Zstd => raise Limit("Zstd writer mip exceeds 64 MiB")
    }
    cursor += padding(cursor, alignment)
    let span = { offset: cursor, length: encoded.length().to_uint64(), }
    if span.end() > file_limit.to_uint64() {
      raise Limit("file output budget")
    }
    payloads[i] = encoded
    spans[i] = span
    sizes[i] = expected
    cursor = span.end()
  }
  let output = @buffer.Buffer(capacity=cursor.to_int())
  output.write_bytesview(identifier)
  output.write_uint_le(format.vk_format)
  output.write_uint_le(format.type_size)
  output.write_uint_le(width.reinterpret_as_uint())
  output.write_uint_le(height.reinterpret_as_uint())
  output.write_uint_le(0)
  output.write_uint_le(array_layers.reinterpret_as_uint())
  output.write_uint_le(faces.reinterpret_as_uint())
  output.write_uint_le(
    if mip_generation {
      0
    } else {
      count.reinterpret_as_uint()
    },
  )
  output.write_uint_le(if compression == Raw { 0 } else { 2 })
  output.write_uint_le(dfd_start.reinterpret_as_uint())
  output.write_uint_le(dfd.length().reinterpret_as_uint())
  output.write_uint_le(kvd_start.reinterpret_as_uint())
  output.write_uint_le(kvd.length().reinterpret_as_uint())
  output.write_uint64_le(0)
  output.write_uint64_le(0)
  for i in 0..<count {
    output.write_uint64_le(spans[i].offset)
    output.write_uint64_le(spans[i].length)
    output.write_uint64_le(sizes[i])
  }
  output.write_bytesview(dfd)
  output.write_bytesview(kvd)
  let mut output_offset = prelude_end.to_uint64()
  for i = count - 1; i >= 0; i = i - 1 {
    write_zeros(output, (spans[i].offset - output_offset).to_int())
    output.write_bytesview(payloads[i])
    output_offset = spans[i].end()
  }
  output.to_bytes()
}

///|
/// Pack existing tightly packed RGBA8 mip pixels into a KTX2 texture. Levels
/// are provided largest first. Each level contains all faces of every layer.
pub fn write_rgba8(
  width : Int32,
  height : Int32,
  levels : ArrayView[Bytes],
  srgb~ : Bool = false,
  array_layers~ : Int32 = 0,
  faces~ : Int32 = 1,
  compression~ : Supercompression = Raw,
  file_limit~ : Int32 = 128 * 1024 * 1024,
) -> Bytes raise TextureError {
  let settings = {
    format: lookup_format(if srgb { 43 } else { 37 }),
    width,
    height,
    array_layers,
    faces,
    dfd: rgba_dfd(srgb),
    kvd: write_metadata(Map([]), compression),
    compression,
    mip_generation: false,
  }
  pack(settings, levels.length(), i => levels[i], file_limit)
}

///|
/// Keep a contiguous mip band and optionally change supercompression. The
/// first kept mip becomes the new base. GPU-compressed blocks and per-image
/// metadata are preserved without transcoding.
pub fn repack(
  file : BytesView,
  first_mip~ : Int32 = 0,
  keep_levels? : Int32,
  compression~ : Supercompression = Raw,
  decoded_limit~ : Int32 = 64 * 1024 * 1024,
  file_limit~ : Int32 = 128 * 1024 * 1024,
) -> Bytes raise TextureError {
  let texture = open_bytes(file)
  let first = texture.level(first_mip)
  let remaining = texture.header.levels - first_mip
  let count = match keep_levels {
    Some(count) => count
    None => remaining
  }
  if count < 1 || count > remaining {
    raise Invalid("requested mip band exceeds source")
  }
  let span = texture.header.dfd
  let dfd = file[span.offset.to_int():span.end().to_int()].to_array()
  dfd[20] = texture.format.bytes_per_block.to_byte()
  let settings = {
    format: texture.format,
    width: first.image.width,
    height: first.image.height,
    array_layers: if texture.header.is_array {
      texture.header.layers
    } else {
      0
    },
    faces: texture.header.faces,
    dfd: Bytes::from_array(dfd),
    kvd: write_metadata(texture.entries, compression),
    compression,
    mip_generation: texture.header.suggest_mip_generation,
  }
  pack(
    settings,
    count,
    i => {
      let mip = first_mip + i
      let { span, .. } = texture.levels[mip]
      texture.decode_level(
        mip,
        file[span.offset.to_int():span.end().to_int()],
        output_limit=decoded_limit,
      )
    },
    file_limit,
  )
}
