///|
#derive(@debug.Debug)
pub suberror MipError {
  Invalid(String)
  Limit(String)
}

///|
pub extend MipError with @debug.Debug::{to_repr}

///|
/// Size of one tightly packed RGBA8 level. Planes follow each other in input order.
pub struct RgbaLevel {
  mip : Int32
  width : Int32
  height : Int32
  plane_bytes : Int32
  total_bytes : Int32
}

///|
fn half_side(side : Int32) -> Int32 {
  if side == 1 {
    1
  } else {
    side / 2
  }
}

///|
/// Plan a complete mip pyramid or its first `levels` levels. The budget
/// counts texel payloads over the whole chain, including the unchanged base.
/// Dimensions follow the KTX2 floor-halving rule, with a minimum of one.
pub fn rgba8_layout(
  width : Int32,
  height : Int32,
  planes~ : Int32 = 1,
  levels? : Int32,
  byte_limit~ : Int32 = 64 * 1024 * 1024,
) -> Array[RgbaLevel] raise MipError {
  guard width > 0 && height > 0 && planes > 0 else {
    raise Invalid("RGBA dimensions and plane count must be positive")
  }
  if levels is Some(n) && n < 1 {
    raise Invalid("level count must include the base")
  }
  guard byte_limit > 0 else {
    raise Limit("mip chain byte limit must be positive")
  }
  let plan : Array[RgbaLevel] = []
  let mut w = width
  let mut h = height
  let mut remaining = byte_limit
  while true {
    // Division before multiplication bounds both the result and intermediate
    // products on hosts with 32-bit buffer indices.
    guard w <= remaining / planes / 4 / h else {
      raise Limit("RGBA mip chain exceeds byte limit")
    }
    let plane_bytes = w * h * 4
    let total_bytes = plane_bytes * planes
    plan.push({
      mip: plan.length(),
      width: w,
      height: h,
      plane_bytes,
      total_bytes,
    })
    remaining -= total_bytes
    if levels == Some(plan.length()) {
      break
    }
    if w == 1 && h == 1 {
      if levels is Some(_) {
        raise Invalid("too many levels for RGBA dimensions")
      }
      break
    }
    w = half_side(w)
    h = half_side(h)
  }
  plan
}
