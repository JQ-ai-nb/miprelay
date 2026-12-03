import { closeSync, fstatSync, openSync, readSync, writeFileSync } from "node:fs";
import * as mip from "../_build/js/release/build/bridge/bridge.js";

const metadataLimit = 256 * 1024;
const payloadLimit = 64 * 1024 * 1024;
const repackLimit = 128 * 1024 * 1024;

function readAt(fd, range, cap) {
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

function parseRange(span) {
  return { offset: BigInt(span.offset), length: BigInt(span.length) };
}

function openTexture(fd, size) {
  const header = readAt(fd, { offset: 0n, length: 80n }, 80);
  const end = mip.prefix_size(header, String(size), metadataLimit);
  const tail = readAt(fd, { offset: 80n, length: BigInt(end - 80) }, metadataLimit);
  const texture = mip.open_texture(Buffer.concat([header, tail]), String(size), metadataLimit);
  return { texture, info: JSON.parse(mip.texture_info(texture)) };
}

function natural(text) {
  const value = Number(text);
  if (!/^\d+$/.test(text) || !Number.isInteger(value) || value > 0x7fffffff) {
    throw new Error("Enter a nonnegative 32-bit integer for mip, layer or face");
  }
  return value;
}

function main(args) {
  const [command, path, ...opts] = args;
  if (!path || !(
    (command === "inspect" && opts.length === 0) ||
    (command === "face" && opts.length === 4) ||
    (command === "repack" && opts.length === 4)
  )) {
    throw new Error([
      "node tools/miprelay.mjs inspect INPUT.ktx2",
      "node tools/miprelay.mjs face INPUT.ktx2 MIP LAYER FACE OUTPUT.bin",
      "node tools/miprelay.mjs repack INPUT.ktx2 FIRST COUNT raw|zstd OUTPUT.ktx2",
    ].join("\n"));
  }
  const fd = openSync(path, "r");
  try {
    const stats = fstatSync(fd, { bigint: true });
    if (!stats.isFile()) throw new Error("Input must be a regular file");
    const size = stats.size;
    if (command === "repack") {
      const [first, count, scheme, output] = opts;
      if (!["raw", "zstd"].includes(scheme)) throw new Error("Choose raw or zstd");
      const file = readAt(fd, { offset: 0n, length: size }, repackLimit);
      const result = mip.repack_texture(file, natural(first), natural(count), scheme === "zstd");
      writeFileSync(output, result, { flag: "wx" });
      console.log(JSON.stringify({ output, bytes: result.length }));
      return;
    }
    const { texture, info } = openTexture(fd, size);
    if (command === "inspect") {
      console.log(JSON.stringify(info, null, 2));
      return;
    }
    const [levelText, layerText, faceText, output] = opts;
    const [level, layer, face] = [levelText, layerText, faceText].map(natural);
    let pixels;
    let fetchedBytes;
    if (info.compression === "raw") {
      const span = parseRange(JSON.parse(mip.file_image(texture, level, layer, face)));
      pixels = readAt(fd, span, payloadLimit);
      fetchedBytes = Number(span.length);
    } else {
      const copy = JSON.parse(mip.gpu_copy(texture, level, layer, face));
      const span = parseRange(info.levels[level].range);
      const encoded = readAt(fd, span, payloadLimit);
      const decoded = mip.decode_level(texture, level, encoded, payloadLimit);
      const start = Number(copy.source.offset);
      pixels = decoded.subarray(start, start + Number(copy.source.length));
      fetchedBytes = Number(span.length);
    }
    writeFileSync(output, pixels, { flag: "wx" });
    console.log(JSON.stringify({ output, bytes: pixels.length, fetchedBytes, prefixBytes: info.prefixBytes }));
  } finally {
    closeSync(fd);
  }
}

try {
  main(process.argv.slice(2));
} catch (error) {
  console.error(error.message);
  process.exitCode = 1;
}
