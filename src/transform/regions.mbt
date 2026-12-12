///|
/// A tile in stored texel coordinates. Width and height are measured in texels
/// even for GPU block formats. Output positions follow the order of these keys.
pub(all) struct RegionSelection {
  key : @standard.SubresourceKey
  rect : @standard.TexelRect
}

///|
/// A physical run of raw blocks and its location in the packed output.
/// Keeping the file position wide also supports small tiles beyond 4 GiB.
priv struct TileRun {
  offset : UInt64
  size : Int32
  destination : Int32
}

///|
/// The geometry has already been checked against the decoded mip. Full-width
/// tiles collapse to one run before the planning limit is applied.
priv struct PlannedTile {
  level : @standard.Level
  layout : @standard.RegionLayout
  destination : Int32
}

///|
const MaxTileRuns = 65_536

///|
/// Group touching and overlapping rows into intervals with no unselected bytes.
/// Each run belongs to one such interval. Split an interval for transport only
/// after computing its union, so a shared byte is always fetched exactly once.
fn plan_raw_tiles(
  runs : Array[TileRun],
  chunk : UInt64,
  wire_limit : Int32,
  max_requests : Int32,
) -> (Array[SelectionStep], Int32) raise TransformError {
  runs.sort_by((a, b) => a.offset.compare(b.offset))
  let steps : Array[SelectionStep] = []
  let mut wire = 0
  let mut fragments = 0
  let mut start = 0
  while start < runs.length() {
    let base = runs[start].offset
    let mut end = base + runs[start].size.to_uint64()
    let mut stop = start + 1
    while stop < runs.length() && runs[stop].offset <= end {
      let run = runs[stop]
      let after = run.offset + run.size.to_uint64()
      if after > end {
        end = after
      }
      stop += 1
    }
    let length = end - base
    wire = account(wire, length, wire_limit, "tile wire budget")
    let count = 1UL + (length - 1) / chunk
    if count > (max_requests - steps.length()).to_uint64() {
      raise Limit("tile request count exceeds budget")
    }
    let first = steps.length()
    let mut pos = base
    while pos < end {
      let n = if end - pos < chunk { end - pos } else { chunk }
      steps.push({ range: { offset: pos, length: n, }, decoded: 0, copies: [], })
      pos += n
    }
    // Direct indexing avoids walking every request for each repeated tile.
    for i in start..<stop {
      let run = runs[i]
      let mut at = run.offset
      let mut written = 0
      let mut request = first + ((at - base) / chunk).to_int()
      while written < run.size {
        // Many repeated tiles with a tiny cap can otherwise explode the plan
        // even when both wire byte count and physical request count are small.
        if fragments >= MaxTileRuns {
          raise Limit("too many tile copy fragments")
        }
        let step = steps[request]
        let source = at - step.range.offset
        let room = (step.range.length - source).to_int()
        let left = run.size - written
        let size = if room < left { room } else { left }
        step.copies.push({
          source: source.to_int(),
          destination: run.destination + written,
          size,
        })
        fragments += 1
        written += size
        at += size.to_uint64()
        request += 1
      }
    }
    start = stop
  }
  (steps, wire)
}

///|
/// One input request and one inflation per selected compressed mip. A frame
/// must fit in one request. The destination of each row is independent of
/// its order on disk, including across array layers, faces and depth slices.
fn plan_compressed_tiles(
  tiles : Array[PlannedTile],
  levels : Int32,
  wire_limit : Int32,
  decoded_limit : Int32,
  max_request_bytes : Int32,
  max_requests : Int32,
) -> (Array[SelectionStep], Int32, Int32) raise TransformError {
  let groups : Array[SelectionStep?] = Array::make(levels, None)
  let mut wire = 0
  let mut decoded = 0
  let mut requests = 0
  for tile in tiles {
    let level = tile.level
    let step = match groups[level.mip] {
      Some(existing) => existing
      None => {
        if requests >= max_requests {
          raise Limit("tile request count exceeds budget")
        }
        if level.span.length > max_request_bytes.to_uint64() {
          raise Limit("one compressed mip exceeds max_request_bytes")
        }
        wire = account(wire, level.span.length, wire_limit, "tile wire budget")
        decoded = account(
          decoded,
          level.decoded_bytes,
          decoded_limit,
          "tile decoded budget",
        )
        let next : SelectionStep = {
          range: level.span,
          decoded: level.decoded_bytes.to_int(),
          copies: [],
        }
        groups[level.mip] = Some(next)
        requests += 1
        next
      }
    }
    // Charging the containing frame bounds each source offset before narrowing.
    let (rows, size) = tile.layout.runs()
    for row in 0..<rows.to_int() {
      let source = tile.layout.first + row.to_uint64() * tile.layout.row_stride
      step.copies.push({
        source: source.to_int(),
        destination: tile.destination + row * size.to_int(),
        size: size.to_int(),
      })
    }
  }
  let steps : Array[SelectionStep] = []
  for mip = levels - 1; mip >= 0; mip = mip - 1 {
    if groups[mip] is Some(step) {
      steps.push(step)
    }
  }
  (steps, wire, decoded)
}

///|
/// Plan tightly packed rectangles with one output span per input selection.
/// Raw reads cover the union of selected blocks. Zstd and ZLIB charge the
/// entire encoded and decoded mip only once. Output counts duplicates.
/// A request may split a raw row at a block boundary, never a compressed frame.
/// Raw, Zstd and ZLIB allow empty lists with zero budgets. BasisLZ always
/// requires transcoding. Selections, runs, output copy fragments and physical
/// requests are each capped at 65,536.
pub fn plan_regions(
  texture : @standard.Container,
  selections : Array[RegionSelection],
  wire_limit~ : Int32 = 64 * 1024 * 1024,
  decoded_limit~ : Int32 = 64 * 1024 * 1024,
  output_limit~ : Int32 = 64 * 1024 * 1024,
  max_request_bytes~ : Int32 = 64 * 1024 * 1024,
  max_requests~ : Int32 = MaxTileRuns,
) -> SelectionPlan raise TransformError {
  if wire_limit < 0 ||
    decoded_limit < 0 ||
    output_limit < 0 ||
    max_request_bytes < 0 ||
    max_requests < 0 {
    raise Invalid("tile budgets must be nonnegative")
  }
  if selections.length() > MaxTileRuns {
    raise Limit("too many tile selections")
  }
  let scheme = texture.header.scheme
  if scheme == 1 {
    raise Invalid("transcode BasisLZ before extracting tiles")
  }
  let outputs : Array[@standard.Span] = []
  let raw : Array[TileRun] = []
  let compressed : Array[PlannedTile] = []
  let mut output = 0
  let mut runs = 0
  let mut chunk = 0UL
  for selection in selections {
    let layout = texture.region_layout(selection.key, selection.rect) catch {
      err => raise selection_error(err)
    }
    let level = texture.level(selection.key.mip) catch {
      err => raise selection_error(err)
    }
    let destination = output
    output = account(
      output,
      layout.output_bytes,
      output_limit,
      "tile output budget",
    )
    outputs.push({
      offset: destination.to_uint64(),
      length: layout.output_bytes,
    })
    let (count, size) = layout.runs()
    runs = account(runs, count, MaxTileRuns, "too many tile row runs")
    if scheme == 0 {
      if chunk == 0 {
        let cap = max_request_bytes.to_uint64()
        chunk = cap - cap % layout.block_bytes
        if chunk == 0 {
          raise Limit("a raw tile block exceeds max_request_bytes")
        }
      }
      let first = level.span.offset + layout.first
      for row in 0..<count.to_int() {
        raw.push({
          offset: first + row.to_uint64() * layout.row_stride,
          size: size.to_int(),
          destination: destination + row * size.to_int(),
        })
      }
    } else {
      compressed.push({ level, layout, destination, })
    }
  }
  let cap = if max_requests < MaxTileRuns { max_requests } else { MaxTileRuns }
  let (steps, wire, decoded) = if scheme == 0 {
    let (steps, wire) = plan_raw_tiles(raw, chunk, wire_limit, cap)
    (steps, wire, 0)
  } else {
    plan_compressed_tiles(
      compressed,
      texture.header.levels,
      wire_limit,
      decoded_limit,
      max_request_bytes,
      cap,
    )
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
