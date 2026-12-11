import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { once } from "node:events";
import { readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";

const { chromium } = await import(process.env.MIPRELAY_PLAYWRIGHT || "playwright");
const child = spawn(process.execPath, [fileURLToPath(new URL("./serve.mjs", import.meta.url)), "0"], {
  stdio: ["ignore", "pipe", "inherit"],
  windowsHide: true,
});

let browser;
try {
  const [line] = await once(child.stdout, "data");
  const endpoint = line.toString().trim();
  const args = JSON.parse(process.env.MIPRELAY_CHROMIUM_ARGS || "[]");
  browser = await chromium.launch({
    channel: "chromium",
    executablePath: process.env.MIPRELAY_CHROMIUM,
    args,
  });
  const page = await browser.newPage();
  const errors = [];
  page.on("pageerror", error => errors.push(error.message));
  const status = page.locator("#status");
  async function waitForStatus() {
    await page.waitForFunction(() => {
      const { mip, error } = document.querySelector("#status").dataset;
      return mip !== undefined || error;
    }, undefined, { timeout: 20000 });
    assert.equal(await status.getAttribute("data-error"), null, await status.textContent());
  }
  // Keep the screenshot independent of WebGPU's own texture readback path.
  // The PNG includes the CSS border. Convert each interior sample's pixel
  // centre to a texture coordinate before comparing with the fixture recipe.
  async function capturePixels() {
    const canvas = page.locator("canvas");
    const box = await canvas.evaluate(el => ({
      x: el.clientLeft, y: el.clientTop, w: el.clientWidth, h: el.clientHeight,
    }));
    const png = await canvas.screenshot({ scale: "css" });
    return page.evaluate(async ({ data, box }) => {
      const blob = new Blob([Uint8Array.from(atob(data), c => c.charCodeAt(0))], { type: "image/png" });
      const image = await createImageBitmap(blob);
      const ctx = new OffscreenCanvas(image.width, image.height).getContext("2d");
      ctx.drawImage(image, 0, 0);
      image.close();
      return [[0.113, 0.307], [0.238, 0.681], [0.358, 0.413], [0.548, 0.174],
              [0.674, 0.927], [0.803, 0.584], [0.982, 0.367]].map(([u, v]) => {
        const x = Math.floor(u * box.w), y = Math.floor(v * box.h);
        return { u: (x + 0.5) / box.w, v: (y + 0.5) / box.h,
          rgba: [...ctx.getImageData(box.x + x, box.y + y, 1, 1).data] };
      });
    }, { data: png.toString("base64"), box });
  }

  // The checked-in Raw and Zstd fixtures share the generator's RGBA8 UNORM
  // gradient and checkerboard. The renderer uses nearest sampling and an
  // sRGB canvas view. Allow two 8-bit steps for display conversion/rounding.
  function expectedColor(u, v, side) {
    const x = Math.floor(u * side), y = Math.floor(v * side);
    const linear = [32 + Math.floor(192 * x / side), 48 + Math.floor(128 * y / side),
      (Math.floor(16 * x / side) + Math.floor(16 * y / side)) % 2 ? 224 : 40];
    const srgb = byte => {
      const value = byte / 255;
      return Math.round(255 * (value <= 0.0031308 ? 12.92 * value : 1.055 * value ** (1 / 2.4) - 0.055));
    };
    return [...linear.map(srgb), 255];
  }

  function checkFrame(points, side) {
    for (const { u, v, rgba } of points) {
      const expected = expectedColor(u, v, side);
      assert.ok(expected.every((c, i) => Math.abs(c - rgba[i]) <= (i === 3 ? 0 : 2)),
        `mip ${side}x${side} at (${u}, ${v}): sampled ${rgba}, expected ${expected}`);
    }
  }

  for (const variant of ["rgba", "zstd"]) {
    let rangeRequests = 0;
    const route = (request) => {
      if (request.headers().range && request.url().endsWith(".ktx2")) rangeRequests++;
    };
    page.on("request", route);
    await page.goto(endpoint + "/?texture=" + variant);
    await waitForStatus();
    const preview = Number(await status.getAttribute("data-bytes"));
    const total = Number(await status.getAttribute("data-total"));
    const initialMip = Number(await status.getAttribute("data-mip"));
    assert.ok(preview < total / 10);
    assert.equal(initialMip, 4);
    const pre = await capturePixels();
    checkFrame(pre, 16);
    await page.locator("#more").click();
    await page.waitForFunction(() => {
      const { mip, error } = document.querySelector("#status").dataset;
      return mip === "0" || error;
    }, undefined, { timeout: 20000 });
    await waitForStatus();
    assert.equal(Number(await status.getAttribute("data-bytes")), total);
    assert.equal(rangeRequests, 4);
    const full = await capturePixels();
    checkFrame(full, 256);
    assert.ok(full.some(({ rgba }, i) => rgba.some((c, j) => Math.abs(c - pre[i].rgba[j]) > 4)),
      "the displayed image must gain detail when mip 0 is uploaded");
    console.log(variant + ": " + preview + "/" + total + " bytes, mip " + initialMip +
      " before detail, " + rangeRequests + " HTTP ranges to full; 7 pixel probes matched at each resolution");
    page.off("request", route);
  }

  // Test the exposed controls against the file's level index, independently
  // of the viewer's summary and the MoonBit planner. Mip 3 follows mip 4.
  await page.goto(endpoint + "/?texture=zstd");
  await waitForStatus();
  const source = await readFile(new URL("../fixtures/preview-zstd.ktx2", import.meta.url));
  const entry = 80 + 3 * 24;
  const offset = source.readBigUInt64LE(entry);
  const wireSize = Number(source.readBigUInt64LE(entry + 8));
  const decodedSize = Number(source.readBigUInt64LE(entry + 16));
  assert.equal(decodedSize, 32 * 32 * 4);
  const wireReads = [];
  const trackRanges = request => {
    if (request.url().endsWith("/preview-zstd.ktx2") && request.headers().range) {
      wireReads.push(request.headers().range);
    }
  };
  const summary = page.locator("#batch");
  const displayedBytes = Number(await status.getAttribute("data-bytes"));
  page.on("request", trackRanges);
  async function tryBudget(wire, decoded) {
    await page.locator("#wire").fill(String(wire));
    await page.locator("#decoded").fill(String(decoded));
    await page.locator("#step").click();
    await page.waitForFunction(() => !document.querySelector("#step").disabled);
  }
  for (const [wire, decoded] of [[wireSize - 1, decodedSize], [wireSize, decodedSize - 1]]) {
    await tryBudget(wire, decoded);
    assert.equal(await summary.getAttribute("data-requests"), "0");
    assert.equal(await summary.getAttribute("data-decoded"), "0");
    assert.equal(await status.getAttribute("data-mip"), "4");
    assert.equal(Number(await status.getAttribute("data-bytes")), displayedBytes);
    assert.deepEqual(wireReads, []);
    checkFrame(await capturePixels(), 16);
  }
  await tryBudget(wireSize, decodedSize);
  assert.deepEqual(wireReads, [`bytes=${offset}-${offset + BigInt(wireSize) - 1n}`]);
  assert.equal(await summary.getAttribute("data-requests"), "1");
  assert.equal(Number(await summary.getAttribute("data-wire")), wireSize);
  assert.equal(Number(await summary.getAttribute("data-decoded")), decodedSize);
  assert.equal(Number(await status.getAttribute("data-bytes")), displayedBytes + wireSize);
  assert.equal(await status.getAttribute("data-mip"), "3");
  checkFrame(await capturePixels(), 32);
  page.off("request", trackRanges);
  console.log(`Interactive Zstd budget: one byte short on either budget caused zero requests; ${wireSize} wire / ${decodedSize} decoded bytes displayed mip 3`);

  await page.goto(endpoint + "/?texture=bc3");
  await waitForStatus();
  assert.equal(await status.getAttribute("data-mip"), "0");
  for (const { rgba } of await capturePixels()) {
    assert.ok(rgba[0] > 230 && rgba[1] < 25 && rgba[2] < 25 && rgba[3] === 255, String(rgba));
  }
  console.log("BC3: all mips uploaded; red sampled from GPU output");

  // A small per-level cap exercises the same boundary as the default 64 MiB
  // without requiring a large asset or allocating its decoded image in CI.
  const limits = await page.evaluate(async () => {
    const { createProgressiveTexture, openRemoteTexture } = await import("/examples/progressive.mjs");
    const remote = await openRemoteTexture("/fixtures/preview-zstd.ktx2");
    const adapter = await navigator.gpu.requestAdapter();
    const device = await adapter.requestDevice();
    let reads = 0;
    const counted = { ...remote, read: span => { reads++; return remote.read(span); } };
    const texture = await createProgressiveTexture(counted, device, { maxDecodedLevelBytes: 16 });
    try {
      const batch = await texture.load(100_000, 100_000);
      const atPreview = [texture.nextMip, reads, texture.fetchedBytes];
      let error;
      try { await texture.load(100_000, 100_000); } catch (e) { error = String(e); }
      if (!texture.view()) throw new Error("the previously uploaded view was lost");
      return { decoded: batch.decodedBytes, atPreview, after: [texture.nextMip, reads, texture.fetchedBytes], error };
    } finally {
      texture.destroy(); device.destroy();
    }
  });
  assert.equal(limits.decoded, "20"); // A 4-byte mip plus a 16-byte mip.
  assert.equal(limits.atPreview[0], 6);
  assert.match(limits.error, /single-level decode buffer limit/);
  assert.deepEqual(limits.after, limits.atPreview);
  console.log("Zstd decode cap: two mips totaling 20 bytes fit a 16-byte buffer; blocked mip caused no HTTP read");

  const retry = await page.evaluate(async () => {
    const { createProgressiveTexture, openRemoteTexture } = await import("/examples/progressive.mjs");
    const remote = await openRemoteTexture("/fixtures/preview.ktx2");
    const adapter = await navigator.gpu.requestAdapter();
    const device = await adapter.requestDevice();
    const wire = [];
    let failAt;
    const texture = await createProgressiveTexture({
      ...remote, async read(span) {
        wire.push(span);
        if (wire.length === failAt) throw new Error("interrupted test read");
        return remote.read(span);
      },
    }, device);
    try {
      await texture.load(4);
      const before = texture.nextMip;
      failAt = wire.length + 2;
      let error;
      try { await texture.load(80, 80, 64); } catch (e) { error = String(e); }
      const after = texture.nextMip;
      if (!texture.view()) throw new Error("preview unavailable after interruption");
      await texture.load(80, 80, 64);
      return { before, after, done: texture.nextMip, error, wire };
    } finally {
      texture.destroy(); device.destroy();
    }
  });
  assert.equal(retry.before, 7);
  assert.equal(retry.after, 7);
  assert.equal(retry.done, 5);
  assert.match(retry.error, /interrupted test read/);
  assert.deepEqual(retry.wire.slice(1, 3), retry.wire.slice(3, 5));
  console.log("interrupted batch: preview cursor unchanged, retry fetched and uploaded both mips");

  const staging = await page.evaluate(async () => {
    const api = await import("/_build/js/release/build/bridge/bridge.js");
    const device = await (await navigator.gpu.requestAdapter()).requestDevice();
    device.pushErrorScope("validation");
    const layout = api.staging_layout(9, 3, 3, 2, 1284);
    const { bytesPerRow, rowsPerImage, size } = JSON.parse(api.staging_info(layout));
    const source = Uint8Array.from({ length: 18 }, (_, i) => i * 9 + 1);
    const packed = api.staging_pack(layout, source);
    const upload = device.createBuffer({ size, usage: GPUBufferUsage.COPY_SRC, mappedAtCreation: true });
    const readback = device.createBuffer({ size, usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ });
    const texture = device.createTexture({ size: [3,3,2], format: "r8unorm",
      usage: GPUTextureUsage.COPY_SRC | GPUTextureUsage.COPY_DST });
    try {
      new Uint8Array(upload.getMappedRange()).set(packed);
      upload.unmap();
      const send = device.createCommandEncoder();
      send.copyBufferToTexture({buffer: upload, bytesPerRow, rowsPerImage}, {texture}, [3,3,2]);
      device.queue.submit([send.finish()]);
      // Change the middle row of layer 1 on the GPU via an independent, tight copy.
      device.queue.writeTexture({ texture, origin: [0,1,1] }, Uint8Array.of(201,202,203), {}, [3,1,1]);
      const receive = device.createCommandEncoder();
      receive.copyTextureToBuffer({texture}, {buffer: readback, bytesPerRow, rowsPerImage}, [3,3,2]);
      device.queue.submit([receive.finish()]);
      await readback.mapAsync(GPUMapMode.READ);
      const result = api.staging_unpack(layout, new Uint8Array(readback.getMappedRange()));
      const actual = Array.from(result);
      readback.unmap();
      const error = await device.popErrorScope();
      if (error) throw new Error(error.message);
      return { actual, bytesPerRow, rowsPerImage, size };
    } finally {
      upload.destroy(); readback.destroy(); texture.destroy(); device.destroy();
    }
  });
  const expectedStaging = Array.from({length: 18}, (_, i) => i * 9 + 1);
  expectedStaging.splice(12, 3, 201, 202, 203);
  assert.deepEqual(staging, { actual: expectedStaging, bytesPerRow: 256, rowsPerImage: 3, size: 1284 });
  console.log("WebGPU staging: two R8 layers survived upload, GPU row replacement and readback");

  await page.route("**/fixtures/preview.ktx2", async route => {
    const request = route.request();
    if (request.headers()["if-match"]) {
      await route.fulfill({ status: 412, body: "" });
    } else {
      await route.continue();
    }
  });
  await page.goto(endpoint);
  await page.waitForFunction(() => document.querySelector("#status").dataset.error === "true");
  assert.match(await status.textContent(), /same strong ETag/);
  console.log("revision mismatch: request rejected before uploading");

  assert.deepEqual(errors, []);
} finally {
  await browser?.close();
  child.kill();
}
