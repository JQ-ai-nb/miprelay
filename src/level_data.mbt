///|
/// Convert exactly one level into GPU-ready texel bytes. The encoded size
/// must match its index entry. Zstd history and output are bounded separately.
pub fn Texture::decode_level(
  self : Texture,
  mip : Int32,
  encoded : BytesView,
  output_limit~ : Int32 = 64 * 1024 * 1024,
) -> Bytes raise TextureError {
  let level = self.level(mip)
  if encoded.length().to_uint64() != level.span.length {
    raise Invalid("encoded byte count for mip \{mip} differs from its index")
  }
  if output_limit < 0 || level.decoded_bytes > output_limit.to_uint64() {
    raise Limit("decoded mip \{mip} exceeds the output budget")
  }
  match self.header.compression {
    Raw => encoded.to_owned()
    Zstd => {
      let expected = level.decoded_bytes.to_int()
      let decoded = @zstd.decompress(
        encoded,
        max_output=expected,
        max_window_bits=26,
      ) catch {
        err => raise Invalid("Zstd mip \{mip}: \{@debug.to_string(err)}")
      }
      if decoded.length() != expected {
        raise Invalid("Zstd mip \{mip} does not match the decoded footprint")
      }
      decoded
    }
  }
}
