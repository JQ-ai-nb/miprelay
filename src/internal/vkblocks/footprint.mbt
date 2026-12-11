///|
let astc_blocks : FixedArray[(Int32, Int32)] = [
  (4, 4),
  (5, 4),
  (5, 5),
  (6, 5),
  (6, 6),
  (8, 5),
  (8, 6),
  (8, 8),
  (10, 5),
  (10, 6),
  (10, 8),
  (10, 10),
  (12, 10),
  (12, 12),
]

///|
/// Vulkan ASTC LDR linear/sRGB pairs share the same block extent.
pub fn astc_ldr_footprint(code : UInt32) -> (Int32, Int32)? {
  if code >= 157 && code <= 184 {
    Some(astc_blocks[((code - 157) / 2).reinterpret_as_int()])
  } else {
    None
  }
}
