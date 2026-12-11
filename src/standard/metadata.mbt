///|
fn ordered_key(before : Bytes, after : BytesView) -> Bool {
  // Lexicographic order on valid UTF-8 is Unicode scalar value order.
  let until = @cmp.minimum(before.length(), after.length())
  for i in 0..<until {
    if before[i] != after[i] {
      return before[i] < after[i]
    }
  }
  before.length() < after.length()
}

///|
fn read_metadata(bytes : BytesView) -> Map[String, Bytes] raise ContainerError {
  let result : Map[String, Bytes] = Map([])
  let mut previous : Bytes? = None
  let mut at = 0
  while at < bytes.length() {
    if bytes.length() - at < 4 {
      raise Invalid("incomplete key/value length")
    }
    let length = u32(bytes, at).to_uint64()
    at += 4
    let remaining = (bytes.length() - at).to_uint64()
    let pad = padding(length, 4)
    if length < 2 || length > remaining || pad > remaining - length {
      raise Invalid("key/value entry exceeds metadata")
    }
    let end = at + length.to_int()
    let entry = bytes[at:end]
    let mut zero = 0
    while zero < entry.length() && entry[zero] != 0 {
      zero += 1
    }
    if zero == 0 ||
      zero == entry.length() ||
      (zero >= 3 && entry[:3] == b"\xef\xbb\xbf"[:]) {
      raise Invalid("missing or invalid metadata key")
    }
    let key_view = entry[:zero]
    let key = @utf8.decode(key_view) catch {
      _ => raise Invalid("metadata key is not UTF-8")
    }
    if previous is Some(prior) && !ordered_key(prior, key_view) {
      raise Invalid("duplicate or out-of-order metadata key")
    }
    previous = Some(key_view.to_owned())
    result[key] = entry[zero + 1:].to_owned()
    at = end + pad.to_int()
    check_zero_padding(bytes, end.to_uint64(), at.to_uint64())
  }
  result
}

///|
fn popcount_faces(mask : Byte) -> UInt32 {
  let mut count = 0U
  for i in 0..<6 {
    if (mask.to_uint() & (1U << i)) != 0 {
      count += 1
    }
  }
  count
}

///|
fn validate_metadata(
  header : Header,
  entries : Map[String, Bytes],
) -> Unit raise ContainerError {
  let incomplete = entries.get("KTXcubemapIncomplete")
  if incomplete is Some(value) {
    if value.length() != 1 ||
      value[0] == 0 ||
      value[0] > 63 ||
      header.face_count != 1 ||
      header.height != header.width ||
      header.depth != 0 ||
      header.layer_count == 0 ||
      header.layer_count % popcount_faces(value[0]) != 0 ||
      entries.contains("KTXanimData") {
      raise Invalid("invalid KTXcubemapIncomplete data or shape")
    }
  }
  if entries.get("KTXanimData") is Some(value) &&
    (header.layer_count == 0 || value.length() != 12) {
    raise Invalid("invalid KTXanimData data or shape")
  }
  if entries.get("KTXorientation") is Some(value) {
    let n = if header.depth > 0 { 3 } else if header.height > 0 { 2 } else { 1 }
    if (value.length() != n && !(value.length() == n + 1 && value[n] == 0)) ||
      !(value[0] == b'r' || value[0] == b'l') ||
      (n >= 2 && !(value[1] == b'd' || value[1] == b'u')) ||
      (n == 3 && !(value[2] == b'i' || value[2] == b'o')) {
      raise Invalid("invalid KTXorientation value")
    }
    if (header.face_count == 6 || incomplete is Some(_)) &&
      value[:2] != b"rd"[:] {
      raise Invalid("cubemap orientation must be rd")
    }
  }

  if entries.get("KTXswizzle") is Some(value) {
    if value.length() != 4 && !(value.length() == 5 && value[4] == 0) {
      raise Invalid("invalid KTXswizzle size")
    }
    for i in 0..<4 {
      match value[i] {
        b'r' | b'g' | b'b' | b'a' | b'0' | b'1' => ()
        _ => raise Invalid("invalid KTXswizzle value")
      }
    }
  }
  if entries.get("KTXglFormat") is Some(value) &&
    (value.length() != 12 || header.vk_format != 0) {
    raise Invalid("KTXglFormat requires 12 bytes and VK_FORMAT_UNDEFINED")
  }
  if entries.get("KTXdxgiFormat__") is Some(value) &&
    (value.length() != 4 || header.vk_format != 0) {
    raise Invalid("KTXdxgiFormat__ requires 4 bytes and VK_FORMAT_UNDEFINED")
  }
  if entries.get("KTXmetalPixelFormat") is Some(value) &&
    (value.length() != 4 || header.vk_format != 0) {
    raise Invalid(
      "KTXmetalPixelFormat requires 4 bytes and VK_FORMAT_UNDEFINED",
    )
  }
  if entries.contains("KTXwriterScParams") && !entries.contains("KTXwriter") {
    raise Invalid("KTXwriterScParams requires KTXwriter")
  }
}
