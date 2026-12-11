///|
/// Pull one mip at a time when the caller can consume each level immediately.
pub struct RgbaMipStream {
  priv layout : Array[RgbaLevel]
  priv planes : Int32
  priv srgb : Bool
  priv mut next_index : Int32
  priv mut previous : Bytes
}

///|
/// Start with tightly packed 2D RGBA8 planes in layer/face order. The first
/// result shares the original bytes; later levels filter each plane separately.
/// The input must use straight alpha. Filtering multiplies linear RGB by
/// alpha, averages the covered area and returns straight RGBA8. An output
/// pixel whose alpha rounds to zero gets transparent black.
///
/// Each level uses the previously quantized level. Cube faces do not sample
/// neighboring faces; this is a plane-local filter, without seam correction.
pub fn stream_rgba8(
  width : Int32,
  height : Int32,
  pixels : Bytes,
  planes~ : Int32 = 1,
  srgb~ : Bool = false,
  levels? : Int32,
  byte_limit~ : Int32 = 64 * 1024 * 1024,
) -> RgbaMipStream raise MipError {
  let layout = rgba8_layout(width, height, planes~, levels?, byte_limit~)
  guard pixels.length() == layout[0].total_bytes else {
    raise Invalid(
      "base length differs from width times height times planes times four",
    )
  }
  { layout, planes, srgb, next_index: 0, previous: pixels, }
}

///|
/// Returns the base on the first call, then progressively smaller levels.
/// Later calls after exhaustion keep returning None. The stream itself
/// retains at most its latest payload between calls.
pub fn RgbaMipStream::next(self : RgbaMipStream) -> (RgbaLevel, Bytes)? {
  let i = self.next_index
  if i == self.layout.length() {
    return None
  }
  let info = self.layout[i]
  let bytes = if i == 0 {
    self.previous
  } else {
    reduce_level(
      self.previous,
      self.layout[i - 1],
      info,
      self.planes,
      self.srgb,
    )
  }
  self.next_index += 1
  self.previous = if self.next_index == self.layout.length() {
    b""
  } else {
    bytes
  }
  Some((info, bytes))
}

///|
/// Generate the level payloads accepted by MipRelay's write_rgba8.
/// When srgb=true pass srgb=true to the writer as well. For an array or
/// cubemap set planes to the number of 2D images in one mip, and pass the
/// corresponding array_layers and faces to the writer.
pub fn generate_rgba8(
  width : Int32,
  height : Int32,
  pixels : Bytes,
  planes~ : Int32 = 1,
  srgb~ : Bool = false,
  levels? : Int32,
  byte_limit~ : Int32 = 64 * 1024 * 1024,
) -> Array[Bytes] raise MipError {
  let stream = stream_rgba8(
    width,
    height,
    pixels,
    planes~,
    srgb~,
    levels?,
    byte_limit~,
  )
  let mips : Array[Bytes] = []
  while stream.next() is Some((_, data)) {
    mips.push(data)
  }
  mips
}
