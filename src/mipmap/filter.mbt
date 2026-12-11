///|
/// Read the RGB transfer curve only. Alpha is linear for both RGBA8 formats.
/// Formula: https://www.w3.org/TR/css-color-4/#predefined-sRGB
fn srgb_to_linear(c : Double) -> Double {
  if c <= 0.04045 {
    c / 12.92
  } else {
    @math.pow((c + 0.055) / 1.055, 2.4)
  }
}

///|
let srgb_values : FixedArray[Double] = FixedArray::makei(256, i => {
  srgb_to_linear(i.to_double() / 255.0)
})

///|
// A pixel is quantized to bin i+1 exactly when it reaches the linear-light
// value of encoded byte i+0.5. Binary search avoids pow in the pixel loop.
let srgb_thresholds : FixedArray[Double] = FixedArray::makei(255, i => {
  srgb_to_linear((i.to_double() + 0.5) / 255.0)
})

///|
fn encode_rgb(value : Double, srgb : Bool) -> Byte {
  if !srgb {
    return (value + 0.5).to_int().to_byte()
  }
  let mut low = 0
  let mut high = 255
  while low < high {
    let mid = (low + high) / 2
    if value < srgb_thresholds[mid] {
      high = mid
    } else {
      low = mid + 1
    }
  }
  low.to_byte()
}

///|
fn input_rgb(byte : Byte, srgb : Bool) -> Double {
  if srgb {
    srgb_values[byte.to_int()]
  } else {
    byte.to_int().to_double()
  }
}

///|
// A destination pixel covers up to three source pixels per axis. Weights
// share a denominator and stay integral, including odd-sized reductions.
#valtype
priv struct Footprint {
  first : Int32
  count : Int32
  left : Double
  middle : Double
  right : Double
}

///|
fn footprint(size : Int32, pos : Int32) -> Footprint {
  if size == 1 {
    return { first: 0, count: 1, left: 1.0, middle: 0.0, right: 0.0, }
  }
  if size % 2 == 0 {
    return { first: pos * 2, count: 2, left: 1.0, middle: 1.0, right: 0.0, }
  }
  // For size 2d+1 the interval starts at 2p+p/d and ends at
  // 2p+2+(p+1)/d. After scaling by d its three overlaps sum to 2d+1.
  let d = size / 2
  {
    first: pos * 2,
    count: 3,
    left: (d - pos).to_double(),
    middle: d.to_double(),
    right: (pos + 1).to_double(),
  }
}

///|
fn Footprint::weight(self : Footprint, i : Int32) -> Double {
  match i {
    0 => self.left
    1 => self.middle
    _ => self.right
  }
}

///|
fn reduce_level(
  pixels : Bytes,
  parent : RgbaLevel,
  child : RgbaLevel,
  planes : Int32,
  srgb : Bool,
) -> Bytes {
  let output = @buffer.Buffer(capacity=child.total_bytes)
  for plane in 0..<planes {
    let start = plane * parent.plane_bytes
    for y in 0..<child.height {
      let ys = footprint(parent.height, y)
      for x in 0..<child.width {
        let xs = footprint(parent.width, x)
        let mut area = 0.0
        let mut coverage = 0.0
        let mut red = 0.0
        let mut green = 0.0
        let mut blue = 0.0
        for ky in 0..<ys.count {
          let row = start + ((ys.first + ky) * parent.width + xs.first) * 4
          for kx in 0..<xs.count {
            let a = row + kx * 4
            let weight = ys.weight(ky) * xs.weight(kx)
            let covered = weight * pixels[a + 3].to_int().to_double()
            area += weight
            coverage += covered
            red += covered * input_rgb(pixels[a], srgb)
            green += covered * input_rgb(pixels[a + 1], srgb)
            blue += covered * input_rgb(pixels[a + 2], srgb)
          }
        }
        let alpha = (coverage / area + 0.5).to_int()
        if alpha == 0 {
          output.write_uint_le(0U)
        } else {
          output.write_byte(encode_rgb(red / coverage, srgb))
          output.write_byte(encode_rgb(green / coverage, srgb))
          output.write_byte(encode_rgb(blue / coverage, srgb))
          output.write_byte(alpha.to_byte())
        }
      }
    }
  }
  output.to_bytes()
}
