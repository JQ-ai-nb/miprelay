///|
#export_name("standard_prefix_size")
pub fn standard_prefix_size(
  bytes : Bytes,
  total : String,
  limit : Int32,
) -> Int32 {
  @standard.read_header(bytes, parse_size(total), metadata_limit=limit).prelude_size catch {
    error => abort(@debug.to_string(error))
  }
}

///|
#export_name("standard_open")
pub fn standard_open(
  bytes : Bytes,
  total : String,
  limit : Int32,
) -> @standard.Container {
  @standard.open_prefix(bytes, parse_size(total), metadata_limit=limit) catch {
    error => abort(@debug.to_string(error))
  }
}

///|
#export_name("standard_info")
pub fn standard_info(container : @standard.Container) -> String {
  let h = container.header
  let levels : Array[Json] = Array::makei(h.levels, index => {
    let level = container.level(index) catch {
      error => abort(@debug.to_string(error))
    }
    {
      "byteOffset": level.span.offset.to_string(),
      "byteLength": level.span.length.to_string(),
      "uncompressedByteLength": level.decoded_bytes.to_string(),
      "width": level.width,
      "height": level.height,
      "depth": level.depth,
    }
  })
  let json : Json = {
    "vkFormat": h.vk_format,
    "typeSize": h.type_size,
    "width": h.width,
    "height": h.height,
    "depth": h.depth,
    "layers": h.layer_count,
    "faces": h.face_count,
    "levelCount": h.declared_level_count,
    "supercompressionScheme": h.scheme,
    "blockDepth": container.descriptor.block_depth,
    "prefixBytes": h.prelude_size,
    "levels": levels,
  }
  json.stringify()
}

///|
#export_name("standard_rebuild")
pub fn standard_rebuild(file : Bytes, first : Int32, count : Int32) -> Bytes {
  try {
    if count == 0 {
      @transform.rebuild(file, first~)
    } else {
      @transform.rebuild(file, first~, count~)
    }
  } catch {
    error => abort(@debug.to_string(error))
  }
}

///|
#export_name("standard_decode_mip")
pub fn standard_decode_mip(
  texture : @standard.Container,
  mip : Int32,
  encoded : Bytes,
  limit : Int32,
) -> Bytes {
  @transform.decode_mip(texture, mip, encoded, output_limit=limit) catch {
    error => abort(@debug.to_string(error))
  }
}

///|
#export_name("standard_recompress")
pub fn standard_recompress(
  file : Bytes,
  scheme : UInt32,
  level : Int32,
) -> Bytes {
  let encoding : @transform.Encoding = match scheme {
    0 => Raw
    2 => Zstd(level)
    3 => Zlib(level)
    _ => abort("unknown output supercompression")
  }
  @transform.rebuild(file, encoding~) catch {
    error => abort(@debug.to_string(error))
  }
}

///|
#export_name("standard_subresource")
pub fn standard_subresource(
  texture : @standard.Container,
  level : Int32,
  layer : UInt32,
  face : UInt32,
  depth : UInt32,
) -> String {
  let span = texture.subresource_span(level, layer, face, depth) catch {
    error => abort(@debug.to_string(error))
  }
  let json : Json = {
    "offset": span.offset.to_string(),
    "length": span.length.to_string(),
  }
  json.stringify()
}

///|
/// The JS adapter passes flat UInt32 mip/layer/face/depth-block tuples. Keep
/// file positions as decimal strings so the host never rounds a 64-bit offset.
#export_name("standard_plan_raw_reads")
pub fn standard_plan_raw_reads(
  texture : @standard.Container,
  words : FixedArray[UInt32],
  cap : Int32,
) -> String {
  if words.length() % 4 != 0 || words.length() > 4 * 4096 || cap <= 0 {
    abort("Invalid selection array or read limit")
  }
  let selections : Array[@standard.SubresourceKey] = Array::makei(
    words.length() / 4,
    i => {
      let at = 4 * i
      if words[at] > 0x7fff_ffffU {
        abort("Mip index exceeds Int32")
      }
      {
        mip: words[at].reinterpret_as_int(),
        layer: words[at + 1],
        face: words[at + 2],
        depth_block: words[at + 3],
      }
    },
  )
  let plan = texture.plan_raw_reads(
    selections,
    max_request_bytes=cap.to_uint64(),
  ) catch {
    error => abort(@debug.to_string(error))
  }
  let requests : Array[Json] = plan.requests.map(span => {
    "offset": span.offset.to_string(),
    "length": span.length.to_string(),
  })
  let slices : Array[Json] = plan.slices.map(slice => {
    "request": slice.request,
    "offset": slice.offset.to_string(),
    "length": slice.length.to_string(),
  })
  let json : Json = { "requests": requests, "slices": slices }
  json.stringify()
}
