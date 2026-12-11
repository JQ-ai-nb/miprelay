///|
// Independent box-filter oracle for small images. Replicate each source
// texel to a destination-width by destination-height tile on an integer
// grid. Every output cell then contains exactly w*h samples. This iterates
// over subpixels rather than reproducing the library's overlap calculation.
fn reference_step(input : Bytes, w : Int32, h : Int32, srgb : Bool) -> Bytes {
  let dw = if w < 2 { 1 } else { w / 2 }
  let dh = if h < 2 { 1 } else { h / 2 }
  let out = @buffer.Buffer()
  for dy in 0..<dh {
    for dx in 0..<dw {
      let sums = [0.0, 0.0, 0.0]
      let mut alpha = 0
      for sy in (dy * h)..<((dy + 1) * h) {
        for sx in (dx * w)..<((dx + 1) * w) {
          let pixel = 4 * (sy / dh * w + sx / dw)
          let a = input[pixel + 3].to_int()
          alpha += a
          for c in 0..<3 {
            let n = input[pixel + c].to_int()
            let linear = if !srgb {
              n.to_double() / 255.0
            } else if n <= 10 {
              n.to_double() / (255.0 * 12.92)
            } else {
              @math.pow((n.to_double() + 255.0 * 0.055) / (255.0 * 1.055), 2.4)
            }
            sums[c] += a.to_double() * linear
          }
        }
      }
      let a8 = (2 * alpha + w * h) / (2 * w * h)
      for channel in sums {
        if a8 == 0 {
          out.write_byte(0)
          continue
        }
        let v = channel / alpha.to_double()
        let encoded = if !srgb {
          v
        } else if v <= 0.0031308 {
          12.92 * v
        } else {
          1.055 * @math.pow(v, 1.0 / 2.4) - 0.055
        }
        // Compensate roundoff at exactly half a code in the floating oracle.
        out.write_byte((encoded * 255.0 + 0.5000000001).to_int().to_byte())
      }
      out.write_byte(a8.to_byte())
    }
  }
  out.to_bytes()
}

///|
test "complete small image chains agree with a subpixel grid oracle" {
  for w in 1..<=9 {
    for h in 1..<=8 {
      let source = Bytes::makei(4 * w * h, i => {
        let pixel = i / 4
        let x = pixel % w
        let y = pixel / w
        // Include both the linear and nonlinear parts of the transfer curve,
        // opaque colors, hidden RGB and mid-alpha coverage.
        match i % 4 {
          0 => ((17 * x + 73 * y) % 256).to_byte()
          1 => ((5 + 3 * x + 2 * y) % 256).to_byte()
          2 => ((251 + 255 * x + 209 * y) % 256).to_byte()
          _ => [0, 1, 63, 128, 254, 255][(x + 3 * y) % 6].to_byte()
        }
      })
      for srgb in [false, true] {
        let result = @mipmap.generate_rgba8(w, h, source, srgb~)
        let mut reference = source
        let mut sw = w
        let mut sh = h
        for i in 1..<result.length() {
          reference = reference_step(reference, sw, sh, srgb)
          if reference != result[i] {
            fail(
              "subpixel reference mismatch at \{w}x\{h}, srgb=\{srgb}, mip \{i}",
            )
          }
          sw = if sw < 2 { 1 } else { sw / 2 }
          sh = if sh < 2 { 1 } else { sh / 2 }
        }
        assert_eq((sw, sh), (1, 1))
      }
    }
  }
}

///|
test "every uniform 8-bit sRGB code is stable at every generated mip" {
  // 256 independently colored planes in one KTX2-style payload. This
  // exhausts the nonlinear conversion table as well as the dark toe.
  let base = Bytes::makei(256 * 3 * 5 * 4, i => {
    let code = i / 60
    match i % 4 {
      0 => code.to_byte()
      1 => (255 - code).to_byte()
      2 => ((code + 10) % 256).to_byte()
      _ => (1 + code % 255).to_byte()
    }
  })
  let actual = @mipmap.generate_rgba8(3, 5, base, planes=256, srgb=true)
  for i, level in actual {
    let plane_bytes = [60, 8, 4][i]
    for code in 0..<256 {
      for at in 0..<plane_bytes {
        assert_eq(level[code * plane_bytes + at], base[code * 60 + at % 4])
      }
    }
  }
}
