///|
fn[A] host(action : () -> A raise @mip.TextureError) -> A {
  action() catch {
    err => abort(@debug.to_string(err))
  }
}

///|
fn parse_size(text : String) -> UInt64 {
  if text.is_empty() {
    abort("empty unsigned byte count")
  }
  let mut number = 0UL
  for char in text {
    if char < '0' || char > '9' {
      abort("invalid unsigned byte count")
    }
    let digit = (char.to_int() - '0'.to_int()).to_uint64()
    if number > (0xffff_ffff_ffff_ffffUL - digit) / 10UL {
      abort("unsigned byte count exceeds 64 bits")
    }
    number = number * 10UL + digit
  }
  number
}

///|
fn span_json(span : @mip.Span) -> Json {
  { "offset": span.offset.to_string(), "length": span.length.to_string() }
}

///|
#export_name("prefix_size")
pub fn prefix_size(bytes : Bytes, total : String, limit : Int32) -> Int32 {
  host(() => {
    @mip.read_header(bytes, parse_size(total), metadata_limit=limit).prelude_size
  })
}

///|
#export_name("open_texture")
pub fn open_texture(
  bytes : Bytes,
  total : String,
  limit : Int32,
) -> @mip.Texture {
  host(() => @mip.open_prefix(bytes, parse_size(total), metadata_limit=limit))
}

///|
#export_name("texture_info")
pub fn texture_info(texture : @mip.Texture) -> String {
  host(() => {
    let header = texture.header
    let levels : Array[Json] = Array::makei(header.levels, i => {
      let level = texture.level(i)
      {
        "mip": i,
        "width": level.image.width,
        "height": level.image.height,
        "range": span_json(level.span),
        "decodedBytes": level.decoded_bytes.to_string(),
      }
    })
    let json : Json = {
      "width": header.width,
      "height": header.height,
      "layers": header.layers,
      "array": header.is_array,
      "faces": header.faces,
      "vkFormat": header.vk_format,
      "format": texture.format.gpu_format,
      "feature": texture.format.feature,
      "compression": if header.compression == Raw {
        "raw"
      } else {
        "zstd"
      },
      "orientation": texture.orientation,
      "swizzle": texture.swizzle,
      "transfer": texture.color.transfer,
      "primaries": texture.color.primaries,
      "premultipliedAlpha": texture.color.premultiplied_alpha,
      "generateMipmaps": header.suggest_mip_generation,
      "size": texture.file_size.to_string(),
      "prefixBytes": header.prelude_size,
      "levels": levels,
    }
    json.stringify()
  })
}

///|
#export_name("plan_batch")
pub fn plan_batch(
  texture : @mip.Texture,
  next : Int32,
  wire : String,
  decoded : String,
  request : String,
) -> String {
  plan_with_level_limit(texture, next, wire, decoded, request, decoded)
}

///|
#export_name("plan_with_level_limit")
pub fn plan_with_level_limit(
  texture : @mip.Texture,
  next : Int32,
  wire : String,
  decoded : String,
  request : String,
  max_level : String,
) -> String {
  host(() => {
    let plan = texture.plan_batch(
      next,
      parse_size(wire),
      parse_size(decoded),
      parse_size(request),
      max_decoded_level=parse_size(max_level),
    )
    let requests : Array[Json] = plan.requests.map(request => {
      "range": span_json(request.span),
      "mips": request.mips,
    })
    let json : Json = {
      "requests": requests,
      "wireBytes": plan.wire_bytes.to_string(),
      "decodedBytes": plan.decoded_bytes.to_string(),
      "nextMip": plan.next_mip,
    }
    json.stringify()
  })
}

///|
#export_name("gpu_texture")
pub fn gpu_texture(
  texture : @mip.Texture,
  features : String,
  max_size : Int32,
  max_layers : Int32,
) -> String {
  host(() => {
    let descriptor = texture.webgpu_texture(
      features.split(",").map(part => part.to_owned()).to_array(),
      max_size,
      max_layers,
    )
    let json : Json = {
      "format": descriptor.format,
      "width": descriptor.width,
      "height": descriptor.height,
      "arrayLayers": descriptor.array_layers,
      "mipLevels": descriptor.mip_levels,
      "viewDimension": descriptor.view_dimension,
    }
    json.stringify()
  })
}

///|
#export_name("gpu_copy")
pub fn gpu_copy(
  texture : @mip.Texture,
  mip : Int32,
  layer : Int32,
  face : Int32,
) -> String {
  host(() => {
    let copy = texture.webgpu_copy(mip, layer, face)
    let json : Json = {
      "width": copy.width,
      "height": copy.height,
      "arrayLayer": copy.array_layer,
      "bytesPerRow": copy.bytes_per_row.to_string(),
      "rowsPerImage": copy.rows_per_image,
      "source": span_json(copy.source),
    }
    json.stringify()
  })
}

///|
#export_name("decode_level")
pub fn decode_level(
  texture : @mip.Texture,
  mip : Int32,
  bytes : Bytes,
  limit : Int32,
) -> Bytes {
  host(() => texture.decode_level(mip, bytes, output_limit=limit))
}

///|
#export_name("file_image")
pub fn file_image(
  texture : @mip.Texture,
  mip : Int32,
  layer : Int32,
  face : Int32,
) -> String {
  host(() => span_json(texture.image_in_file(mip, layer, face)).stringify())
}

///|
#export_name("repack_texture")
pub fn repack_texture(
  file : Bytes,
  first : Int32,
  keep : Int32,
  zstd : Bool,
) -> Bytes {
  host(() => {
    @mip.repack(
      file,
      first_mip=first,
      keep_levels=keep,
      compression=if zstd { Zstd } else { Raw },
    )
  })
}
