import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { once } from "node:events";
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
  async function capturePoint() {
    const png = await page.locator("canvas").screenshot();
    return page.evaluate(async data => {
      const blob = new Blob([Uint8Array.from(atob(data), c => c.charCodeAt(0))], { type: "image/png" });
      const image = await createImageBitmap(blob);
      const surface = new OffscreenCanvas(image.width, image.height);
      const ctx = surface.getContext("2d");
      ctx.drawImage(image, 0, 0);
      return [...ctx.getImageData(Math.floor(image.width * 0.35), Math.floor(image.height * 0.61), 1, 1).data];
    }, png.toString("base64"));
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
    assert.ok(preview < total / 10 && initialMip > 0);
    const pre = await capturePoint();
    assert.ok(pre[0] > 80 && pre[1] > 80 && pre[3] === 255, String(pre));
    await page.locator("#more").click();
    await page.waitForFunction(() => {
      const { mip, error } = document.querySelector("#status").dataset;
      return mip === "0" || error;
    }, undefined, { timeout: 20000 });
    await waitForStatus();
    assert.equal(Number(await status.getAttribute("data-bytes")), total);
    assert.equal(rangeRequests, 4);
    const full = await capturePoint();
    assert.ok(full[0] > 80 && full[1] > 80 && full[3] === 255, String(full));
    console.log(variant + ": " + preview + "/" + total + " bytes, mip " + initialMip +
      " before detail, " + rangeRequests + " HTTP ranges to full");
    page.off("request", route);
  }

  await page.goto(endpoint + "/?texture=bc3");
  await waitForStatus();
  assert.equal(await status.getAttribute("data-mip"), "0");
  const bcPixel = await capturePoint();
  assert.ok(bcPixel[0] > 230 && bcPixel[1] < 25 && bcPixel[2] < 25, String(bcPixel));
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
