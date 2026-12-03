import * as mip from "../_build/js/release/build/bridge/bridge.js";

const HEADER = 80;
const METADATA_LIMIT = 256 * 1024;
const BUFFER_LIMIT = 64 * 1024 * 1024;

function rangeOf(value) {
  return { offset: BigInt(value.offset), length: BigInt(value.length) };
}

async function readRange(url, range, revision, signal) {
  const { offset, length } = range;
  if (length <= 0n || length > BigInt(BUFFER_LIMIT)) throw new Error("Invalid range size");
  const end = offset + length - 1n;
  const headers = { Range: "bytes=" + offset + "-" + end };
  if (revision) headers["If-Match"] = revision.tag;

  const response = await fetch(url, { headers, signal });
  const match = /^bytes (\d+)-(\d+)\/(\d+)$/.exec(response.headers.get("Content-Range") || "");
  const tag = response.headers.get("ETag");
  const encoding = response.headers.get("Content-Encoding");
  const valid = response.status === 206 && match &&
    BigInt(match[1]) === offset && BigInt(match[2]) === end && BigInt(match[3]) > end &&
    tag && /^"[^"]*"$/.test(tag) &&
    (!encoding || encoding === "identity") &&
    (!revision || (tag === revision.tag && BigInt(match[3]) === revision.total)) &&
    response.body;
  if (!valid) {
    await response.body?.cancel();
    throw new Error("Expected an exact HTTP 206 response from the same strong ETag");
  }

  const reader = response.body.getReader();
  const bytes = new Uint8Array(Number(length));
  let filled = 0;
  try {
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      if (value.length > bytes.length - filled) throw new Error("Range sent extra bytes");
      bytes.set(value, filled);
      filled += value.length;
    }
  } finally {
    await reader.cancel();
    reader.releaseLock();
  }
  if (filled !== bytes.length) throw new Error("Range ended early");
  return { bytes, revision: { tag, total: BigInt(match[3]) } };
}

export async function openRemoteTexture(url, { signal } = {}) {
  const initial = await readRange(url, { offset: 0n, length: BigInt(HEADER) }, null, signal);
  const total = String(initial.revision.total);
  const end = mip.prefix_size(initial.bytes, total, METADATA_LIMIT);
  const prelude = new Uint8Array(end);
  prelude.set(initial.bytes);
  const tail = await readRange(url, { offset: BigInt(HEADER), length: BigInt(end - HEADER) },
    initial.revision, signal);
  prelude.set(tail.bytes, HEADER);
  const texture = mip.open_texture(prelude, total, METADATA_LIMIT);
  const info = JSON.parse(mip.texture_info(texture));
  return {
    texture, info,
    async read(span) {
      return (await readRange(url, rangeOf(span), initial.revision, signal)).bytes;
    },
  };
}

export async function createProgressiveTexture(remote, device) {
  const { texture, info } = remote;
  const layout = JSON.parse(mip.gpu_texture(texture, [...device.features].join(","),
    device.limits.maxTextureDimension2D, device.limits.maxTextureArrayLayers));
  const gpu = device.createTexture({
    size: [layout.width, layout.height, layout.arrayLayers],
    format: layout.format,
    mipLevelCount: layout.mipLevels,
    usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST,
  });
  let nextMip = layout.mipLevels - 1;
  let fetched = info.prefixBytes;
  let loading = false;

  return {
    get nextMip() { return nextMip; },
    get fetchedBytes() { return fetched; },
    view() {
      const baseMipLevel = nextMip + 1;
      if (baseMipLevel === layout.mipLevels) throw new Error("No uploaded level");
      return gpu.createView({
        dimension: layout.viewDimension,
        baseMipLevel,
        mipLevelCount: layout.mipLevels - baseMipLevel,
      });
    },
    destroy() { gpu.destroy(); },
    async load(wireBudget, decodedBudget = wireBudget, requestLimit = BUFFER_LIMIT) {
      if (loading) throw new Error("A mip batch is already loading");
      if (!Number.isSafeInteger(decodedBudget) || decodedBudget < 0) {
        throw new Error("Invalid decoded byte budget");
      }
      const maxRequest = Math.min(requestLimit, BUFFER_LIMIT);
      const plan = JSON.parse(mip.plan_batch(texture, nextMip, String(wireBudget),
        String(decodedBudget), String(maxRequest)));
      if (plan.requests.length === 0) return plan;

      loading = true;
      device.pushErrorScope("validation");
      let gpuError;
      try {
        for (const request of plan.requests) {
          const data = await remote.read(request.range);
          fetched += data.length;
          const base = BigInt(request.range.offset);
          for (const index of request.mips) {
            const level = info.levels[index];
            const start = Number(BigInt(level.range.offset) - base);
            const encoded = data.subarray(start, start + Number(level.range.length));
            const decoded = mip.decode_level(texture, index, encoded,
              Math.min(decodedBudget, BUFFER_LIMIT));
            for (let layer = 0; layer < info.layers; layer++) {
              for (let face = 0; face < info.faces; face++) {
                const copy = JSON.parse(mip.gpu_copy(texture, index, layer, face));
                const offset = Number(copy.source.offset);
                const image = decoded.subarray(offset, offset + Number(copy.source.length));
                device.queue.writeTexture(
                  { texture: gpu, mipLevel: index, origin: [0, 0, copy.arrayLayer] },
                  image, { bytesPerRow: Number(copy.bytesPerRow), rowsPerImage: copy.rowsPerImage },
                  [copy.width, copy.height, 1],
                );
              }
            }
          }
        }
        await device.queue.onSubmittedWorkDone();
      } finally {
        try {
          gpuError = await device.popErrorScope();
        } finally {
          loading = false;
        }
      }
      if (gpuError) throw gpuError;
      nextMip = plan.nextMip;
      return plan;
    },
  };
}
