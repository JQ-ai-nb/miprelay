///|
/// Lossless supercompression to apply to each selected mip independently.
pub(all) enum Encoding {
  Raw
  Zstd(Int32)
  Zlib(Int32)
}

///|
fn Encoding::scheme(self : Encoding) -> UInt32 {
  match self {
    Raw => 0
    Zstd(_) => 2
    Zlib(_) => 3
  }
}

///|
fn Encoding::options(self : Encoding) -> Bytes? raise TransformError {
  match self {
    Raw => None
    Zstd(level) if level >= 1 && level <= 22 =>
      Some(@utf8.encode("--zstd \{level}\u0000"))
    Zlib(level) if level >= 1 && level <= 9 =>
      Some(@utf8.encode("--zlib \{level}\u0000"))
    _ => raise Invalid("Zstd levels are 1 to 22 and ZLIB levels are 1 to 9")
  }
}

///|
fn encode_level(
  bytes : Bytes,
  encoding : Encoding,
) -> Bytes raise TransformError {
  match encoding {
    Raw => bytes
    Zstd(level) => {
      let bound = @zstd.encoder_memory_bound(
        level~,
        content_size=bytes.length().to_int64(),
      )
      if bound > 256L * 1024L * 1024L {
        raise Limit("Zstd encoder exceeds memory budget at the chosen level")
      }
      @zstd.compress(bytes, level~, checksum=true)
    }
    Zlib(level) => @zlib.compress(bytes, level~)
  }
}

///|
/// Decode exactly the encoded bytes of a mip from a parsed container index.
/// Accepts bytes read from a file or remote range using level.span.
pub fn decode_mip(
  texture : @standard.Container,
  mip : Int32,
  encoded : BytesView,
  output_limit~ : Int32 = 64 * 1024 * 1024,
) -> Bytes raise TransformError {
  let level = texture.level(mip) catch {
    error => raise Invalid(@debug.to_string(error))
  }
  if texture.header.scheme == 1 {
    raise Invalid("BasisLZ mips require a format-specific transcoder")
  }
  if level.span.length != encoded.length().to_uint64() {
    raise Invalid("encoded mip byte count differs from its index")
  }
  if output_limit < 1 || level.decoded_bytes > output_limit.to_uint64() {
    raise Limit("decoded mip exceeds byte budget")
  }
  inflate_level(texture.header.scheme, encoded, level.decoded_bytes.to_int())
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
