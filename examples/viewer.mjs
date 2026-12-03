import { createProgressiveTexture, openRemoteTexture } from "./progressive.mjs";

const canvas = document.querySelector("canvas");
const status = document.querySelector("#status");
const more = document.querySelector("#more");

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
  const report = async () => {
    await draw(texture.view());
    const level = info.levels[texture.nextMip + 1];
    status.textContent = level.width + " × " + level.height + " · 已读取 " +
      texture.fetchedBytes + " / " + info.size + " 字节";
    status.dataset.mip = String(level.mip);
    status.dataset.bytes = String(texture.fetchedBytes);
    status.dataset.total = info.size;
    more.disabled = texture.nextMip < 0;
  };

  await texture.load(4096, 4096);
  await report();
  more.addEventListener("click", async () => {
    more.disabled = true;
    try {
      await texture.load(1_000_000);
      await report();
    } catch (error) {
      errorMessage(error);
      more.disabled = false;
    }
  });
}

start().catch(errorMessage);
