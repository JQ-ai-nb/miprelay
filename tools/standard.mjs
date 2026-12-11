import { spawnSync } from "node:child_process";
import {
  closeSync, constants, copyFileSync, existsSync, fstatSync, mkdtempSync, openSync,
  rmdirSync, statSync, unlinkSync, writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import * as mip from "../_build/js/release/build/bridge/bridge.js";
import { natural, readAt, uint32Index } from "./file.mjs";

const metadataLimit = 16 * 1024 * 1024;
const fileLimit = 128 * 1024 * 1024;
const decodedLimit = 64 * 1024 * 1024;
const targets = new Set([
  "etc-rgb", "etc-rgba", "eac-r11", "eac-rg11", "bc1", "bc3", "bc4", "bc5",
  "bc7", "astc", "r8", "rg8",
  "rgb8", "rgba8",
]);

function readStandard(fd, size) {
  const head = readAt(fd, { offset: 0n, length: 80n }, 80);
  const end = mip.standard_prefix_size(head, String(size), metadataLimit);
  const tail = readAt(fd, { offset: 80n, length: BigInt(end - 80) }, metadataLimit);
  const texture = mip.standard_open(Buffer.concat([head, tail]), String(size), metadataLimit);
  return { texture, info: JSON.parse(mip.standard_info(texture)) };
}

function inspectFile(path) {
  const fd = openSync(path, "r");
  try {
    const stat = fstatSync(fd, { bigint: true });
    if (!stat.isFile()) throw new Error("Input must be a regular file");
    return readStandard(fd, stat.size);
  } finally {
    closeSync(fd);
  }
}

function tool(args) {
  const result = spawnSync(process.env.MIPRELAY_KTX || "ktx", args, {
    encoding: "utf8", timeout: 120_000, windowsHide: true,
  });
  if (result.error?.code === "ENOENT") {
    throw new Error("Install Khronos KTX-Software or set MIPRELAY_KTX to the ktx executable");
  }
  if (result.error) throw result.error;
  if (result.status !== 0) {
    throw new Error(result.stderr.trim() || result.stdout.trim() || "Khronos ktx failed");
  }
}

function outputFromTool(args, output, validate) {
  const dir = mkdtempSync(join(tmpdir(), "miprelay-"));
  const staged = join(dir, validate ? "output.ktx2" : "output.bin");
  try {
    tool([...args, staged]);
    if (validate) {
      inspectFile(staged);
      tool(["validate", staged]);
    }
    copyFileSync(staged, output, constants.COPYFILE_EXCL);
    console.log(JSON.stringify({ bytes: statSync(staged).size }));
  } finally {
    if (existsSync(staged)) unlinkSync(staged);
    rmdirSync(dir);
  }
}

function loweredTarget(target) {
  if (!targets.has(target)) throw new Error("Enter a supported KTX transcode target");
  return target;
}

function extractArgs(info, level, layer, face, depth) {
  const entry = info.levels[level];
  if (!entry || layer >= Math.max(1, info.layers) || face >= info.faces || depth >= entry.depth) {
    throw new Error("Requested mip/layer/face/depth does not exist");
  }
  const flags = ["--level", String(level)];
  if (info.layers > 0) flags.push("--layer", String(layer));
  if (info.faces > 1) flags.push("--face", String(face));
  if (info.depth > 0) flags.push("--depth", String(depth));
  return flags;
}

function decodeLevel(fd, texture, info, level) {
  const entry = info.levels[level];
  const size = BigInt(entry.uncompressedByteLength);
  if (size === 0n) throw new Error("BasisLZ mip needs transcode-standard");
  if (size > BigInt(decodedLimit)) throw new Error("Decoded mip exceeds byte budget");
  const encoded = readAt(fd,
    { offset: BigInt(entry.byteOffset), length: BigInt(entry.byteLength) }, fileLimit);
  return mip.standard_decode_mip(texture, level, encoded, decodedLimit);
}

function extractBlocks(fd, texture, info, level, layer, face, depth) {
  const entry = info.levels[level];
  const range = JSON.parse(mip.standard_subresource(texture, level, layer, face, depth));
  const offset = BigInt(range.offset);
  const length = BigInt(range.length);
  if (info.supercompressionScheme === 0) {
    return readAt(fd, { offset: BigInt(entry.byteOffset) + offset, length }, decodedLimit);
  }
  const decoded = decodeLevel(fd, texture, info, level);
  return decoded.subarray(Number(offset), Number(offset + length));
}

const batchSelectionLimit = 4096;

function extractBatch(fd, texture, info, [output, ...keys]) {
  if (info.supercompressionScheme !== 0) {
    throw new Error("batch-standard requires a KTX2 without supercompression; use extract-standard for a compressed input");
  }
  const words = new Uint32Array(keys.length * 4);
  for (const [i, key] of keys.entries()) {
    const parts = key.split(":");
    if (parts.length !== 4) throw new Error("Expected MIP:LAYER:FACE:DEPTH_BLOCK");
    words.set([natural(parts[0]), ...parts.slice(1).map(uint32Index)], i * 4);
  }
  const plan = JSON.parse(mip.standard_plan_raw_reads(texture, words, decodedLimit));
  // Validate the entire result size (including duplicates) before any payload
  // read or file creation. A single request buffer is live alongside the output.
  let total = 0n;
  const copies = plan.requests.map(() => []);
  const slices = plan.slices.map((slice, i) => {
    const start = total;
    const length = BigInt(slice.length);
    total += length;
    if (total > BigInt(decodedLimit)) throw new Error("Batch output exceeds 64 MiB");
    copies[slice.request].push({
      source: Number(slice.offset), size: Number(length), dest: Number(start),
    });
    return { key: keys[i], offset: Number(start), length: Number(length) };
  });
  const data = Buffer.alloc(Number(total));
  let fetchedBytes = 0;
  for (const [i, span] of plan.requests.entries()) {
    const bytes = readAt(fd,
      { offset: BigInt(span.offset), length: BigInt(span.length) }, decodedLimit);
    for (const { source, size, dest } of copies[i]) {
      if (bytes.copy(data, dest, source, source + size) !== size) {
        throw new Error("Planned slice exceeds its fetched range or output");
      }
    }
    fetchedBytes += bytes.length;
  }
  writeFileSync(output, data, { flag: "wx" });
  console.log(JSON.stringify({
    bytes: data.length, fetchedBytes, requests: plan.requests.length,
    prefixBytes: info.prefixBytes, slices,
  }));
}

const arities = {
  "inspect-standard": [0],
  "validate-standard": [0],
  "rewrite-standard": [1, 3],
  "level-standard": [2],
  "extract-standard": [5, 7],
  "transcode-standard": [2],
  "compress-standard": [3],
  "encode-standard": [2],
};

export function runStandard(args) {
  const [action, input, ...rest] = args;
  const valid = action === "batch-standard"
    ? rest.length >= 2 && rest.length <= batchSelectionLimit + 1
    : Object.hasOwn(arities, action) && arities[action].includes(rest.length);
  if (!input || !valid) {
    throw new Error([
      "node tools/miprelay.mjs inspect-standard INPUT",
      "node tools/miprelay.mjs validate-standard INPUT",
      "node tools/miprelay.mjs rewrite-standard INPUT OUTPUT [FIRST COUNT]",
      "node tools/miprelay.mjs level-standard INPUT MIP OUTPUT.bin",
      "node tools/miprelay.mjs extract-standard INPUT MIP LAYER FACE DEPTH OUTPUT.bin [--target TARGET]",
      "node tools/miprelay.mjs batch-standard INPUT OUTPUT.bin MIP:LAYER:FACE:DEPTH_BLOCK [...] (1 to 4096 selections)",
      "node tools/miprelay.mjs transcode-standard INPUT TARGET OUTPUT.ktx2",
      "node tools/miprelay.mjs compress-standard INPUT raw|zstd|zlib LEVEL OUTPUT.ktx2",
      "node tools/miprelay.mjs encode-standard INPUT basis-lz|uastc OUTPUT.ktx2",
    ].join("\n"));
  }

  const path = resolve(input);
  const fd = openSync(path, "r");
  try {
    const stat = fstatSync(fd, { bigint: true });
    if (!stat.isFile()) throw new Error("Input must be a regular file");
    const { texture, info } = readStandard(fd, stat.size);
    if (action === "batch-standard") return extractBatch(fd, texture, info, rest);
    if (action === "inspect-standard") {
      console.log(JSON.stringify(info, null, 2));
      return;
    }
    if (action === "rewrite-standard") {
      const [output, first, count] = rest;
      const keep = count === undefined ? 0 : natural(count);
      if (count !== undefined && keep === 0) throw new Error("Kept mip count must be positive");
      const bytes = readAt(fd, { offset: 0n, length: stat.size }, fileLimit);
      const rewritten = mip.standard_rebuild(bytes, first === undefined ? 0 : natural(first), keep);
      writeFileSync(output, rewritten, { flag: "wx" });
      console.log(JSON.stringify({ bytes: rewritten.length }));
      return;
    }
    if (action === "level-standard") {
      const [level, output] = rest;
      const index = natural(level);
      if (!info.levels[index]) throw new Error("Requested mip does not exist");
      const decoded = decodeLevel(fd, texture, info, index);
      writeFileSync(output, decoded, { flag: "wx" });
      console.log(JSON.stringify({ bytes: decoded.length }));
      return;
    }

    if (action === "extract-standard" && rest.length === 5 && info.supercompressionScheme !== 1) {
      const [level, layer, face, depth, output] = rest;
      const decoded = extractBlocks(fd, texture, info,
        natural(level), uint32Index(layer), uint32Index(face), uint32Index(depth));
      writeFileSync(output, decoded, { flag: "wx" });
      console.log(JSON.stringify({ bytes: decoded.length }));
      return;
    }
    if (action === "compress-standard") {
      const [codec, level, output] = rest;
      const n = natural(level);
      const modes = { raw: 0, zstd: 2, zlib: 3 };
      const valid = codec === "raw" ? n === 0 :
        codec === "zstd" ? n >= 1 && n <= 22 : codec === "zlib" && n >= 1 && n <= 9;
      if (!valid) throw new Error("Use raw 0, zstd 1–22 or zlib 1–9");
      const bytes = readAt(fd, { offset: 0n, length: stat.size }, fileLimit);
      const encoded = mip.standard_recompress(bytes, modes[codec], n);
      writeFileSync(output, encoded, { flag: "wx" });
      console.log(JSON.stringify({ bytes: encoded.length }));
      return;
    }
    if (stat.size > BigInt(fileLimit)) throw new Error("File exceeds the Khronos adapter byte budget");
    if (action === "validate-standard") {
      tool(["validate", path]);
      console.log(JSON.stringify({ valid: true }));
    } else if (action === "extract-standard") {
      const [mip, layer, face, depth, output, option, target] = rest;
      const flags = extractArgs(info, natural(mip), uint32Index(layer), uint32Index(face),
        uint32Index(depth));
      const hasTarget = rest.length === 7;
      if (hasTarget && option !== "--target") throw new Error("Use --target TARGET");
      if (hasTarget) flags.push("--transcode", loweredTarget(target));
      outputFromTool(["extract", "--raw", ...flags, path], output, false);
    } else if (action === "transcode-standard") {
      const [target, output] = rest;
      outputFromTool(["transcode", "--target", loweredTarget(target), path], output, true);
    } else {
      const [codec, output] = rest;
      if (!["basis-lz", "uastc"].includes(codec)) throw new Error("Use basis-lz or uastc");
      outputFromTool(["encode", "--codec", codec, path], output, true);
    }
  } finally {
    closeSync(fd);
  }
}
