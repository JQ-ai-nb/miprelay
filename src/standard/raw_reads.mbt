///|
/// Identify one independently addressable image slice. `depth_block` is a
/// texel-block index along z, or zero for a 1D/2D image.
pub(all) struct SubresourceKey {
  mip : Int32
  layer : UInt32
  face : UInt32
  depth_block : UInt32
}

///|
/// Locate an input selection in a fetched response. `offset` is relative to
/// the start of `requests[request]`, never an absolute file position.
#derive(Eq, @debug.Debug)
pub struct ReadSlice {
  request : Int32
  offset : UInt64
  length : UInt64
}

///|
pub extend ReadSlice with Eq::{equal, not_equal}

///|
pub extend ReadSlice with @debug.Debug::{to_repr}

///|
/// Fetch `requests` in any order using their absolute file offsets. The i-th
/// entry of `slices` recovers selection i, including repeated selections.
pub struct RawReadPlan {
  requests : Array[Span]
  slices : Array[ReadSlice]
}

///|
/// Plan exact sparse file reads for scheme 0 using only the metadata prefix.
/// Ranges are in ascending file order. Adjacent selected slices share a
/// request when the combined length fits the cap. Duplicate selections share
/// bytes. Unselected payload and alignment padding are never fetched.
/// A single slice must fit in one request. A zero cap is invalid.
/// Accepts up to 65,536 selections, including duplicates, per call.
/// Uses O(n log n) time and O(n) memory without reading the payload.
pub fn Container::plan_raw_reads(
  self : Container,
  selections : Array[SubresourceKey],
  max_request_bytes~ : UInt64 = 0xffff_ffff_ffff_ffffUL,
) -> RawReadPlan raise ContainerError {
  if self.header.scheme != 0 {
    raise Unsupported("direct file slices require an unsupercompressed mip")
  }
  if max_request_bytes == 0 {
    raise Invalid("max_request_bytes must be positive")
  }
  if selections.length() > 65_536 {
    raise Limit("at most 65536 subresources can be planned at once")
  }
  let ordered : Array[(Span, Int32)] = []
  for i, key in selections {
    let rel = self.subresource_span(
      key.mip,
      key.layer,
      key.face,
      key.depth_block,
    )
    if rel.length > max_request_bytes {
      raise Limit("one selected subresource exceeds max_request_bytes")
    }
    // Parse-time bounds guarantee the complete level fits inside file_size.
    // subresource_span returns a disjoint equal-sized partition of that level.
    let base = self.levels[key.mip].span.offset
    ordered.push(({ offset: base + rel.offset, length: rel.length, }, i))
  }
  ordered.sort_by((a, b) => a.0.offset.compare(b.0.offset))
  let requests : Array[Span] = []
  let slices : Array[ReadSlice] = Array::make(selections.length(), {
    request: 0,
    offset: 0,
    length: 0,
  })
  for item in ordered {
    let (span, index) = item
    let last = requests.length() - 1
    if last >= 0 {
      let run = requests[last]
      if span.offset < run.end() {
        // Nonidentical selections are disjoint, so this can only be a duplicate.
        slices[index] = {
          request: last,
          offset: span.offset - run.offset,
          length: span.length,
        }
        continue
      }
      if span.offset == run.end() &&
        span.length <= max_request_bytes - run.length {
        slices[index] = {
          request: last,
          offset: run.length,
          length: span.length,
        }
        requests[last] = {
          offset: run.offset,
          length: run.length + span.length,
        }
        continue
      }
    }
    slices[index] = {
      request: requests.length(),
      offset: 0,
      length: span.length,
    }
    requests.push(span)
  }
  { requests, slices, }
}
