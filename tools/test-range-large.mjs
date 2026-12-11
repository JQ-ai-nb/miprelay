// Build a valid asset whose compressed wire size hides a mip just over the
// browser's 64 MiB per-level decoder limit. Run after the release JS build.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtemp, open, readFile, rmdir, unlink } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import * as mip from "../_build/js/release/build/bridge/bridge.js";

const ktx = process.env.MIPRELAY_KTX || "ktx";
const dir = await mkdtemp(join(tmpdir(), "miprelay-zstd-budget-"));
const base = join(dir, "base.raw"), preview = join(dir, "preview.raw"), out = join(dir, "test.ktx2");
const cap = 64 * 1024 * 1024;
try {
  const sizes = [4097 * 4096 * 4, 2048 * 2048 * 4];
  for (const [i, path] of [base, preview].entries()) {
    const f = await open(path, "wx");
    try {
      await f.truncate(sizes[i]);
      await f.write(Buffer.from([0x91, 0xe4]), 0, 2, sizes[i] - 2);
    } finally { await f.close(); }
  }
  execFileSync(ktx, ["create", "--raw", "--format", "R8G8B8A8_UNORM",
    "--width", "4097", "--height", "4096", "--levels", "2", "--zstd", "3", base, preview, out]);
  execFileSync(ktx, ["validate", out]);
  // Only read the requested metadata and the preview mip from the finished file.
  const source = await open(out, "r");
  try {
    let fetched = 0;
    async function read(offset, count) {
      const bytes = Buffer.alloc(count);
      let used = 0;
      while (used < count) {
        const { bytesRead } = await source.read(bytes, used, count - used, offset + used);
        assert.ok(bytesRead);
        used += bytesRead;
      }
      fetched += used;
      return bytes;
    }
    const total = (await source.stat()).size;
    const header = await read(0, 80);
    const n = mip.prefix_size(header, String(total), 262144);
    const texture = mip.open_texture(Buffer.concat([header, await read(80, n - 80)]), String(total), 262144);
    const budget = String(2 * cap);
    const unrestricted = JSON.parse(mip.plan_batch(texture, 1, budget, budget, String(cap)));
    assert.equal(unrestricted.nextMip, -1);
    const limited = next => JSON.parse(mip.plan_with_level_limit(texture, next, budget, budget, String(cap), String(cap)));
    const batch = limited(1);
    assert.equal(batch.nextMip, 0);
    assert.equal(batch.decodedBytes, String(sizes[1]));
    assert.deepEqual(batch.requests.map(x => x.mips), [[1]]);
    const range = batch.requests[0].range;
    const frame = await read(Number(range.offset), Number(range.length));
    const decoded = mip.decode_level(texture, 1, frame, cap);
    assert.deepEqual(Buffer.from(decoded.buffer, decoded.byteOffset, decoded.byteLength), await readFile(preview));
    assert.deepEqual(limited(0).requests, []);
    assert.ok(fetched < total);
    console.log(`Khronos-validated Zstd texture: ${fetched}/${total} wire bytes read; ${sizes[1]} preview bytes verified; ${sizes[0]}-byte base mip excluded at ${cap} bytes`);
  } finally { await source.close(); }
} finally {
  for (const file of [base, preview, out]) {
    try { await unlink(file); } catch (error) { if (error.code !== "ENOENT") throw error; }
  }
  await rmdir(dir);
}
