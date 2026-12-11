///|
pub struct RangeRequest {
  span : Span
  mips : Array[Int32]
}

///|
pub struct Batch {
  requests : Array[RangeRequest]
  wire_bytes : UInt64
  decoded_bytes : UInt64
  /// Index to pass to the next call after every request in this batch succeeds.
  /// A value of -1 means the base level has been reached.
  next_mip : Int32
}

///|
/// Select a contiguous sequence of mips, smallest first, without exceeding
/// either byte budget. Adjacent source ranges can share one request. Budget
/// accounting includes every byte of padding fetched between combined mips.
/// max_decoded_level can bound an individual decoder buffer independently of
/// the total decoded budget for a batch of multiple mips.
/// An empty batch with a nonnegative next_mip can be retried with a larger
/// budget. Committing the cursor is the responsibility of the caller.
pub fn Texture::plan_batch(
  self : Texture,
  next_mip : Int32,
  wire_budget : UInt64,
  decoded_budget : UInt64,
  max_request : UInt64,
  merge_gap~ : UInt64 = 15,
  max_decoded_level~ : UInt64 = 0xffff_ffff_ffff_ffffUL,
) -> Batch raise TextureError {
  if next_mip < -1 || next_mip >= self.header.levels {
    raise Invalid("mip cursor out of bounds")
  }
  let requests : Array[RangeRequest] = []
  let mut wire_bytes = 0UL
  let mut decoded_bytes = 0UL
  let mut cursor = next_mip
  while cursor >= 0 {
    let level = self.levels[cursor]
    let remaining = wire_budget - wire_bytes
    if level.decoded_bytes > max_decoded_level ||
      level.decoded_bytes > decoded_budget - decoded_bytes ||
      level.span.length > remaining ||
      level.span.length > max_request {
      break
    }
    let mut combined = false
    if requests.last() is Some(prior) {
      let gap = level.span.offset - prior.span.end()
      let merged = level.span.end() - prior.span.offset
      if gap <= merge_gap &&
        merged <= max_request &&
        gap <= remaining - level.span.length {
        prior.mips.push(cursor)
        requests[requests.length() - 1] = {
          span: { offset: prior.span.offset, length: merged, },
          mips: prior.mips,
        }
        wire_bytes += gap
        combined = true
      }
    }
    if !combined {
      requests.push({ span: level.span, mips: [cursor], })
    }
    wire_bytes += level.span.length
    decoded_bytes += level.decoded_bytes
    cursor -= 1
  }
  { requests, wire_bytes, decoded_bytes, next_mip: cursor, }
}
