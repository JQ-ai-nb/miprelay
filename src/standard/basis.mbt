///|
/// An ETC1S image descriptor. Slice spans address the source KTX2 file.
#derive(@debug.Debug)
pub struct BasisImage {
  flags : UInt32
  rgb : Span
  alpha : Span?
}

///|
pub extend BasisImage with @debug.Debug::{to_repr}

///|
/// Parsed BasisLZ global data layout. Codebook spans address the source file.
pub struct BasisGlobal {
  endpoint_count : UInt32
  selector_count : UInt32
  image_count : UInt64
  endpoints : Span
  selectors : Span
  tables : Span
  extension : Span
  priv images : Bytes
  priv layer_count : UInt32
  priv face_count : UInt32
  priv levels : Array[Level]
  priv level_starts : Array[UInt64]
}

///|
fn basis_image(
  images : BytesView,
  index : UInt64,
  level : Level,
) -> BasisImage raise ContainerError {
  let at = (20UL * index).to_int()
  let flags = u32(images, at)
  let rgb = {
    offset: u32(images, at + 4).to_uint64(),
    length: u32(images, at + 8).to_uint64(),
  }
  let alpha = {
    offset: u32(images, at + 12).to_uint64(),
    length: u32(images, at + 16).to_uint64(),
  }
  if (flags & 0xffff_fffdU) != 0 ||
    rgb.length == 0 ||
    (alpha.length == 0 && alpha.offset != 0) {
    raise Invalid("invalid BasisLZ image flags or slice sizes")
  }
  rgb.check(level.span.length, "BasisLZ RGB slice")
  alpha.check(level.span.length, "BasisLZ alpha slice")
  {
    flags,
    rgb: { offset: level.span.offset + rgb.offset, length: rgb.length, },
    alpha: if alpha.length == 0 {
      None
    } else {
      Some({ offset: level.span.offset + alpha.offset, length: alpha.length, })
    },
  }
}

///|
fn read_basis_global(
  bytes : BytesView,
  header : Header,
  descriptor : Descriptor,
  levels : Array[Level],
  has_animation : Bool,
) -> BasisGlobal raise ContainerError {
  let counts = u32(bytes, 0)
  let endpoints_length = u32(bytes, 4).to_uint64()
  let selectors_length = u32(bytes, 8).to_uint64()
  let tables_length = u32(bytes, 12).to_uint64()
  let extension_length = u32(bytes, 16).to_uint64()
  if extension_length != 0 {
    raise Invalid("ETC1S extended global data is reserved")
  }
  let maximum_images = ((bytes.length() - 20) / 20).to_uint64()
  let images_per_depth = header.layers().to_uint64() *
    header.face_count.to_uint64()
  let starts : Array[UInt64] = []
  let mut image_count = 0UL
  for level in levels {
    starts.push(image_count)
    let count = checked_multiply(images_per_depth, level.depth.to_uint64())
    if count > maximum_images - image_count {
      raise Invalid("BasisLZ image table exceeds global data")
    }
    image_count += count
  }
  let table_end = 20UL + 20UL * image_count
  if table_end + endpoints_length + selectors_length + tables_length !=
    bytes.length().to_uint64() {
    raise Invalid("BasisLZ global data size disagrees with its index")
  }
  let images = bytes[20:table_end.to_int()]
  for mip, level in levels {
    let start = starts[mip]
    let stop = start + images_per_depth * level.depth.to_uint64()
    let initial_layer_end = start +
      header.face_count.to_uint64() * level.depth.to_uint64()
    for i in start..<stop {
      let image = basis_image(images, i, level)
      if (descriptor.sample_count == 2) != (image.alpha is Some(_)) {
        raise Invalid("BasisLZ alpha slices disagree with the descriptor")
      }
      if image.flags == 2 && (!has_animation || i < initial_layer_end) {
        raise Invalid("unexpected BasisLZ P-frame")
      }
    }
  }
  let endpoints = {
    offset: header.sgd.offset + table_end,
    length: endpoints_length,
  }
  let selectors = { offset: endpoints.end(), length: selectors_length, }
  let tables = { offset: selectors.end(), length: tables_length, }
  let extension = { offset: tables.end(), length: extension_length, }
  {
    endpoint_count: counts & 0xffff,
    selector_count: counts >> 16,
    image_count,
    endpoints,
    selectors,
    tables,
    extension,
    images: images.to_owned(),
    layer_count: header.layers(),
    face_count: header.face_count,
    levels,
    level_starts: starts,
  }
}

///|
/// Retrieve the indexed BasisLZ slices without reading the mip payload.
pub fn BasisGlobal::image(
  self : BasisGlobal,
  mip : Int32,
  layer : UInt32,
  face : UInt32,
  depth_slice : UInt32,
) -> BasisImage raise ContainerError {
  guard self.levels.get(mip) is Some(level) else {
    raise Invalid("BasisLZ mip index out of range")
  }
  if layer >= self.layer_count ||
    face >= self.face_count ||
    depth_slice >= level.depth {
    raise Invalid("BasisLZ image index out of range")
  }
  let offset = (
      layer.to_uint64() * self.face_count.to_uint64() + face.to_uint64()
    ) *
    level.depth.to_uint64() +
    depth_slice.to_uint64()
  basis_image(self.images[:], self.level_starts[mip] + offset, level)
}
