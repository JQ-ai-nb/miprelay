///|
fn selection_key(
  words : FixedArray[UInt32],
  at : Int32,
) -> @standard.SubresourceKey {
  if words[at] > 0x7fff_ffffU {
    abort("Mip index exceeds Int32")
  }
  {
    mip: words[at].reinterpret_as_int(),
    layer: words[at + 1],
    face: words[at + 2],
    depth_block: words[at + 3],
  }
}

///|
fn selection_keys(
  words : FixedArray[UInt32],
) -> Array[@standard.SubresourceKey] {
  if words.length() % 4 != 0 || words.length() > 4 * 4096 {
    abort("Expected at most 4096 mip/layer/face/depth tuples")
  }
  Array::makei(words.length() / 4, i => selection_key(words, 4 * i))
}

///|
#export_name("make_mips_rgba8")
pub fn make_mips_rgba8(
  width : Int32,
  height : Int32,
  pixels : Bytes,
  srgb : Bool,
) -> Bytes {
  let levels = @mipmap.generate_rgba8(width, height, pixels, srgb~) catch {
    e => abort(@debug.to_string(e))
  }
  host(() => @mip.write_rgba8(width, height, levels, srgb~))
}

///|
#export_name("region_plan")
pub fn region_plan(
  texture : @standard.Container,
  mip : Int32,
  layer : UInt32,
  face : UInt32,
  depth : UInt32,
  x : UInt32,
  y : UInt32,
  width : UInt32,
  height : UInt32,
) -> String {
  let plan = texture.plan_raw_region(
    { mip, layer, face, depth_block: depth, },
    { x, y, width, height, },
  ) catch {
    e => abort(@debug.to_string(e))
  }
  let ranges : Array[Json] = plan.requests.map(r => {
    "offset": r.offset.to_string(),
    "length": r.length.to_int(),
  })
  let json : Json = {
    "ranges": ranges,
    "bytes": plan.output_bytes.to_int(),
    "rowBytes": plan.row_bytes.to_int(),
    "blockRows": plan.block_rows.to_int(),
  }
  json.stringify()
}

///|
#export_name("selection_plan")
pub fn selection_plan(
  texture : @standard.Container,
  words : FixedArray[UInt32],
  limit : Int32,
) -> @transform.SelectionPlan {
  @transform.plan_selections(
    texture,
    selection_keys(words),
    output_limit=limit,
    decoded_limit=limit,
    wire_limit=limit,
  ) catch {
    e => abort(@debug.to_string(e))
  }
}

///|
#export_name("tiles_plan")
pub fn tiles_plan(
  texture : @standard.Container,
  words : FixedArray[UInt32],
  limit : Int32,
) -> @transform.SelectionPlan {
  if words.length() % 8 != 0 || words.length() > 8 * 4096 {
    abort("Expected at most 4096 tile selections of eight integers each")
  }
  let tiles : Array[@transform.RegionSelection] = Array::makei(
    words.length() / 8,
    i => {
      let at = i * 8
      {
        key: selection_key(words, at),
        rect: {
          x: words[at + 4],
          y: words[at + 5],
          width: words[at + 6],
          height: words[at + 7],
        },
      }
    },
  )
  @transform.plan_regions(
    texture,
    tiles,
    output_limit=limit,
    decoded_limit=limit,
    wire_limit=limit,
  ) catch {
    e => abort(@debug.to_string(e))
  }
}

///|
#export_name("selection_summary")
pub fn selection_summary(
  plan : @transform.SelectionPlan,
  count : Int32,
) -> String {
  if count < 0 || count > 4096 {
    abort("Invalid selection count")
  }
  let slices : Array[Json] = Array::makei(count, i => {
    let s = plan.output_span(i) catch { e => abort(@debug.to_string(e)) }
    { "offset": s.offset.to_int(), "length": s.length.to_int() }
  })
  let json : Json = {
    "bytes": plan.output_bytes,
    "fetchedBytes": plan.wire_bytes,
    "decodedBytes": plan.decoded_bytes,
    "requests": plan.read_count(),
    "slices": slices,
  }
  json.stringify()
}

///|
#export_name("selection_read")
pub fn selection_read(
  plan : @transform.SelectionPlan,
  read : (String, Int32) -> Bytes,
) -> Bytes {
  plan.execute(r => read(r.offset.to_string(), r.length.to_int())) catch {
    e => abort(@debug.to_string(e))
  }
}
