import { readSync } from "node:fs";

export function readAt(fd, range, cap) {
  const { offset, length } = range;
  if (length > BigInt(cap)) throw new Error("Read exceeds byte budget");
  const out = Buffer.alloc(Number(length));
  let filled = 0;
  while (filled < out.length) {
    const n = readSync(fd, out, filled, out.length - filled, offset + BigInt(filled));
    if (!n) throw new Error("File ended before the requested range");
    filled += n;
  }
  return out;
}

function boundedInteger(text, maximum, message) {
  const value = Number(text);
  if (!/^\d+$/.test(text) || !Number.isInteger(value) || value > maximum) {
    throw new Error(message);
  }
  return value;
}

export function natural(text) {
  return boundedInteger(text, 0x7fffffff, "Expected an integer between 0 and 2147483647");
}

// The standard container API represents layer, face and depth with KTX2 UInt32.
// The WebGPU profile uses signed MoonBit Int32 and keeps its own limit.
export function uint32Index(text) {
  return boundedInteger(text, 0xffffffff, "Expected an integer between 0 and 4294967295");
}
