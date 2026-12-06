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

export function natural(text) {
  const value = Number(text);
  if (!/^\d+$/.test(text) || !Number.isInteger(value) || value > 0x7fffffff) {
    throw new Error("Enter a nonnegative 32-bit integer for mip, layer or face");
  }
  return value;
}
