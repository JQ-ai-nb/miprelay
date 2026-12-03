///|
let header_size : Int32 = 80

///|
let identifier : Bytes = b"\xABKTX 20\xBB\r\n\x1A\n"

///|
/// Errors at the format and data-source boundary.
#derive(@debug.Debug)
pub suberror TextureError {
  Truncated(String)
  Invalid(String)
  Unsupported(String)
  Limit(String)
}

///|
/// A half-open byte range with coordinates relative to the source file.
#derive(Eq, @debug.Debug)
pub(all) struct Span {
  offset : UInt64
  length : UInt64
}

///|
fn Span::check(
  self : Span,
  total : UInt64,
  section : String,
) -> Unit raise TextureError {
  if self.offset > total || self.length > total - self.offset {
    raise Truncated(section)
  }
}

///|
fn Span::end(self : Span) -> UInt64 {
  self.offset + self.length
}

///|
fn u32(bytes : BytesView, offset : Int32) -> UInt32 {
  bytes[offset].to_uint() |
  (bytes[offset + 1].to_uint() << 8) |
  (bytes[offset + 2].to_uint() << 16) |
  (bytes[offset + 3].to_uint() << 24)
}

///|
fn u64(bytes : BytesView, offset : Int32) -> UInt64 {
  u32(bytes, offset).to_uint64() | (u32(bytes, offset + 4).to_uint64() << 32)
}

///|
fn int_field(value : UInt32, name : String) -> Int32 raise TextureError {
  if value > 0x7fff_ffffU {
    raise Limit(name)
  }
  value.reinterpret_as_int()
}

///|
pub extend TextureError with @debug.Debug::{to_repr}

///|
pub extend Span with Eq::{equal, not_equal}

///|
pub extend Span with @debug.Debug::{to_repr}
