import { createProgressiveTexture, openRemoteTexture } from "./progressive.mjs";

const canvas = document.querySelector("canvas");
const status = document.querySelector("#status");
const more = document.querySelector("#more");
const step = document.querySelector("#step");
const budgets = document.querySelector("#budgets");
const next = document.querySelector("#next");
const summary = document.querySelector("#batch");

function renderer(device, info) {
  const context = canvas.getContext("webgpu");
  const format = navigator.gpu.getPreferredCanvasFormat();
  const viewFormat = format + "-srgb";
  context.configure({ device, format, viewFormats: [viewFormat], alphaMode: "opaque" });
  const channels = { r: "pixel.r", g: "pixel.g", b: "pixel.b", a: "pixel.a", 0: "0.0", 1: "1.0" };
  const x = info.orientation[0] === "l" ? "1.0 - in.uv.x" : "in.uv.x";
  const y = info.orientation[1] === "u" ? "1.0 - in.uv.y" : "in.uv.y";
  const rgba = [...info.swizzle].map(channel => channels[channel]).join(", ");
  const module = device.createShaderModule({ code: [
    "struct Vertex { @builtin(position) pos: vec4<f32>, @location(0) uv: vec2<f32> };",
    "@vertex fn vs(@builtin(vertex_index) index: u32) -> Vertex {",
    "  let p = array<vec2<f32>, 3>(vec2(-1.0, 1.0), vec2(3.0, 1.0), vec2(-1.0, -3.0))[index];",
    "  return Vertex(vec4(p, 0.0, 1.0), vec2((1.0 + p.x) * 0.5, (1.0 - p.y) * 0.5)); }",
    "@group(0) @binding(0) var tex: texture_2d<f32>;",
    "@group(0) @binding(1) var sample_tex: sampler;",
    "@fragment fn fs(in: Vertex) -> @location(0) vec4<f32> {",
    "  let pixel = textureSampleLevel(tex, sample_tex, vec2(" + x + ", " + y + "), 0.0);",
    "  return vec4(" + rgba + "); }",
  ].join("\n") });
  const pipeline = device.createRenderPipeline({
    layout: "auto",
    vertex: { module, entryPoint: "vs" },
    fragment: { module, entryPoint: "fs", targets: [{ format: viewFormat }] },
    primitive: { topology: "triangle-list" },
  });
  const sampler = device.createSampler();
  return async view => {
    const bindGroup = device.createBindGroup({
      layout: pipeline.getBindGroupLayout(0),
      entries: [{ binding: 0, resource: view }, { binding: 1, resource: sampler }],
    });
    const cmd = device.createCommandEncoder();
    const pass = cmd.beginRenderPass({
      colorAttachments: [{
        view: context.getCurrentTexture().createView({ format: viewFormat }),
        clearValue: [0.04, 0.06, 0.08, 1], loadOp: "clear", storeOp: "store",
      }],
    });
    pass.setPipeline(pipeline);
    pass.setBindGroup(0, bindGroup);
    pass.draw(3);
    pass.end();
    device.queue.submit([cmd.finish()]);
    await device.queue.onSubmittedWorkDone();
  };
}

function errorMessage(error) {
  status.textContent = error.message;
  status.dataset.error = "true";
}

async function start() {
  if (!navigator.gpu) throw new Error("需要支持 WebGPU 的浏览器");
  const id = new URL(location.href).searchParams.get("texture");
  const asset = id === "bc3" ? "bc3" : id === "zstd" ? "preview-zstd" : "preview";
  const remote = await openRemoteTexture("/fixtures/" + asset + ".ktx2");
  const adapter = await navigator.gpu.requestAdapter();
  if (!adapter) throw new Error("当前浏览器没有可用的 WebGPU 适配器");
  const { info } = remote;
  const features = info.feature ? [info.feature] : [];
  if (features.some(feature => !adapter.features.has(feature))) {
    throw new Error("当前适配器缺少 " + info.feature);
  }
  const device = await adapter.requestDevice({ requiredFeatures: features });
  device.addEventListener("uncapturederror", event => errorMessage(event.error));
  const texture = await createProgressiveTexture(remote, device);
  const draw = renderer(device, info);
  const updateButtons = busy => {
    step.disabled = more.disabled = busy || texture.nextMip < 0;
  };
  const report = async batch => {
    if (batch.requests.length) await draw(texture.view());
    const shown = info.levels[texture.nextMip + 1];
    status.textContent = shown.width + " × " + shown.height + " · 已读取 " +
      texture.fetchedBytes + " / " + info.size + " 字节";
    status.dataset.mip = String(shown.mip);
    status.dataset.bytes = String(texture.fetchedBytes);
    status.dataset.total = info.size;
    const pending = info.levels[texture.nextMip];
    if (pending) {
      next.textContent = `下一级 ${pending.width} × ${pending.height} 至少需传输 ${pending.range.length} 字节、解压 ${pending.decodedBytes} 字节。`;
    } else {
      next.textContent = "已显示最高分辨率。";
    }
    summary.textContent = (batch.requests.length ? "" : "预算不足，保留当前预览。") +
      `本批读取 ${batch.requests.length} 个区间、${batch.wireBytes} 字节，解压后 ${batch.decodedBytes} 字节。`;
    summary.dataset.requests = String(batch.requests.length);
    summary.dataset.wire = batch.wireBytes;
    summary.dataset.decoded = batch.decodedBytes;
  };
  await report(await texture.load(4096, 4096));
  updateButtons(false);
  async function loadWithBudgets(wireBudget, decodedBudget) {
    updateButtons(true);
    try {
      await report(await texture.load(wireBudget, decodedBudget));
    } catch (error) {
      // The previous texture view remains usable. Report a retryable failure
      // without replacing the dimensions of the last successful preview.
      summary.textContent = error.message;
    } finally {
      updateButtons(false);
    }
  }
  budgets.addEventListener("submit", event => {
    event.preventDefault();
    if (step.disabled || !budgets.reportValidity()) return;
    void loadWithBudgets(budgets.elements.namedItem("wire").valueAsNumber, budgets.elements.namedItem("decoded").valueAsNumber);
  });
  more.addEventListener("click", () => void loadWithBudgets(1_000_000, 1_000_000));
}

start().catch(errorMessage);
