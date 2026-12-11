///|
/// Public footprint of a complete extraction. Reads are in physical file order;
/// the output contains the selections in the caller's order, including duplicates.
/// All limits count content bytes, excluding metadata and codec working memory.
pub struct SelectionPlan {
  wire_bytes : Int32
  decoded_bytes : Int32
  output_bytes : Int32
  priv scheme : UInt32
  priv steps : Array[SelectionStep]
  priv outputs : Array[@standard.Span]
}

///|
priv struct SelectionCopy {
  source : Int32
  destination : Int32
  size : Int32
}

///|
priv struct SelectionStep {
  range : @standard.Span
  // Zero for direct raw reads; otherwise the indexed size after inflation.
  decoded : Int32
  copies : Array[SelectionCopy]
}

///|
fn account(
  used : Int32,
  additional : UInt64,
  limit : Int32,
  reason : String,
) -> Int32 raise TransformError {
  if additional > (limit - used).to_uint64() {
    raise Limit(reason)
  }
  used + additional.to_int()
}

///|
fn selection_error(err : @standard.ContainerError) -> TransformError {
  match err {
    Limit(message) => Limit(message)
    _ => Invalid(@debug.to_string(err))
  }
}

///|
/// Make a full plan before allocating a pixel buffer or reading any payload.
/// Raw ranges are exact selections. Zstd and ZLIB each require the complete
/// encoded frame of every selected mip; unrelated frames are never requested.
/// wire_limit counts application payload reads, decoded_limit counts the sum of
/// inflated mip lengths once per mip (zero for Raw), and output_limit includes
/// repeated selections. An empty selection is valid with three zero limits.
pub fn plan_selections(
  texture : @standard.Container,
  selections : Array[@standard.SubresourceKey],
  wire_limit~ : Int32 = 64 * 1024 * 1024,
  decoded_limit~ : Int32 = 64 * 1024 * 1024,
  output_limit~ : Int32 = 64 * 1024 * 1024,
) -> SelectionPlan raise TransformError {
  if wire_limit < 0 || decoded_limit < 0 || output_limit < 0 {
    raise Invalid("selection budgets must be nonnegative")
  }
  if selections.length() > 65_536 {
    raise Limit("at most 65536 selections can be extracted in one batch")
  }
  let scheme = texture.header.scheme
  if scheme != 0 && scheme != 2 && scheme != 3 {
    raise Invalid("batch extraction supports Raw, Zstd and ZLIB mips")
  }
  let steps : Array[SelectionStep] = []
  let outputs : Array[@standard.Span] = []
  let mut output = 0
  let mut decoded = 0
  let mut wire = 0
  if scheme == 0 {
    let raw = texture.plan_raw_reads(selections) catch {
      err => raise selection_error(err)
    }
    for range in raw.requests {
      wire = account(wire, range.length, wire_limit, "selection wire budget")
      steps.push({ range, decoded: 0, copies: [], })
    }
    for location in raw.slices {
      let destination = output
      output = account(
        output,
        location.length,
        output_limit,
        "selection output budget",
      )
      steps[location.request].copies.push({
        source: location.offset.to_int(),
        destination,
        size: location.length.to_int(),
      })
      outputs.push({ offset: destination.to_uint64(), length: location.length, })
    }
  } else {
    // KTX2 permits only as many levels as its maximum dimension requires.
    // Group in linear time without allocating a row for each array layer.
    let groups : Array[Array[SelectionCopy]] = Array::makei(
      texture.header.levels,
      _ => [],
    )
    for key in selections {
      let loc = texture.subresource_span(
        key.mip,
        key.layer,
        key.face,
        key.depth_block,
      ) catch {
        err => raise selection_error(err)
      }
      if groups[key.mip].is_empty() {
        let level = texture.level(key.mip) catch {
          err => raise selection_error(err)
        }
        wire = account(
          wire,
          level.span.length,
          wire_limit,
          "selection wire budget",
        )
        decoded = account(
          decoded,
          level.decoded_bytes,
          decoded_limit,
          "selection decoded budget",
        )
      }
      // Charging the containing mip first bounds loc.offset before narrowing.
      let destination = output
      output = account(
        output,
        loc.length,
        output_limit,
        "selection output budget",
      )
      groups[key.mip].push({
        source: loc.offset.to_int(),
        destination,
        size: loc.length.to_int(),
      })
      outputs.push({ offset: destination.to_uint64(), length: loc.length, })
    }
    // Small mips come first physically. Do not combine independent frames:
    // a downstream reader needs at most one encoded and one decoded mip live.
    for mip = groups.length() - 1; mip >= 0; mip = mip - 1 {
      if !groups[mip].is_empty() {
        let level = texture.level(mip) catch {
          err => raise selection_error(err)
        }
        steps.push({
          range: level.span,
          decoded: level.decoded_bytes.to_int(),
          copies: groups[mip],
        })
      }
    }
  }
  {
    scheme,
    steps,
    outputs,
    wire_bytes: wire,
    decoded_bytes: decoded,
    output_bytes: output,
  }
}

///|
pub fn SelectionPlan::read_count(self : SelectionPlan) -> Int32 {
  self.steps.length()
}

///|
/// Absolute offset and encoded length of one physical read.
pub fn SelectionPlan::request(
  self : SelectionPlan,
  index : Int32,
) -> @standard.Span raise TransformError {
  if index < 0 || index >= self.steps.length() {
    raise Invalid("selection request index out of range")
  }
  self.steps[index].range
}

///|
/// Position of selection i in the packed output, relative to its first byte.
pub fn SelectionPlan::output_span(
  self : SelectionPlan,
  index : Int32,
) -> @standard.Span raise TransformError {
  if index < 0 || index >= self.outputs.length() {
    raise Invalid("selection output index out of range")
  }
  self.outputs[index]
}

///|
/// State for an asynchronous range source. Keep the underlying source revision
/// fixed and deliver the response to next_request(). Invalid responses leave
/// the cursor unchanged, so the caller can retry the same request.
pub struct SelectionReader {
  priv plan : SelectionPlan
  priv mut cursor : Int32
  priv mut storage : FixedArray[Byte]
  priv mut result : Bytes?
}

///|
pub fn SelectionPlan::reader(self : SelectionPlan) -> SelectionReader {
  {
    plan: self,
    cursor: 0,
    storage: FixedArray::make(self.output_bytes, 0),
    result: None,
  }
}

///|
pub fn SelectionReader::next_request(self : SelectionReader) -> @standard.Span? {
  if self.cursor < self.plan.steps.length() {
    Some(self.plan.steps[self.cursor].range)
  } else {
    None
  }
}

///|
/// Accept one encoded response. Decode and check its complete size before
/// scattering bytes into their final positions; return no partial output.
pub fn SelectionReader::accept(
  self : SelectionReader,
  encoded : Bytes,
  range? : @standard.Span,
) -> Unit raise TransformError {
  guard self.cursor < self.plan.steps.length() else {
    raise Invalid("no pending selection request")
  }
  let step = self.plan.steps[self.cursor]
  if range is Some(actual) && actual != step.range {
    raise Invalid("selection response identifies a different file range")
  }
  if encoded.length().to_uint64() != step.range.length {
    raise Invalid("selection response length differs from requested range")
  }
  let payload = if step.decoded == 0 {
    encoded
  } else {
    inflate_level(self.plan.scheme, encoded, step.decoded)
  }
  for copy in step.copies {
    self.storage.blit_from_bytes(
      copy.destination,
      payload,
      copy.source,
      copy.size,
    )
  }
  self.cursor += 1
}

///|
/// The immutable result is only available after every expected response. Calling
/// finish again returns the same bytes and does not copy the output again.
pub fn SelectionReader::finish(
  self : SelectionReader,
) -> Bytes raise TransformError {
  if self.cursor != self.plan.steps.length() {
    raise Invalid("selection is incomplete")
  }
  match self.result {
    Some(bytes) => bytes
    None => {
      // Transfer the only mutable reference. The cursor is already exhausted,
      // and no later accept() can write through this buffer.
      let bytes = self.storage.unsafe_reinterpret_as_bytes()
      self.storage = []
      self.result = Some(bytes)
      bytes
    }
  }
}

///|
/// Convenience for a synchronous source. A failed read propagates unchanged.
pub fn SelectionPlan::execute(
  self : SelectionPlan,
  read : (@standard.Span) -> Bytes raise,
) -> Bytes raise {
  let reader = self.reader()
  while reader.next_request() is Some(span) {
    reader.accept(read(span))
  }
  reader.finish()
}
