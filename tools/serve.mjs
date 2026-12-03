import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { createServer } from "node:http";

const files = new Map([
  ["/", ["/examples/index.html", "text/html; charset=utf-8"]],
  ["/examples/viewer.mjs", ["/examples/viewer.mjs", "text/javascript"]],
  ["/examples/progressive.mjs", ["/examples/progressive.mjs", "text/javascript"]],
  ["/_build/js/release/build/bridge/bridge.js",
    ["/_build/js/release/build/bridge/bridge.js", "text/javascript"]],
  ...["preview", "preview-zstd", "bc3"].map(name => {
    const path = "/fixtures/" + name + ".ktx2";
    return [path, [path, "image/ktx2"]];
  }),
].map(([route, [path, type]]) => {
  const bytes = readFileSync(new URL(".." + path, import.meta.url));
  const tag = '"' + createHash("sha256").update(bytes).digest("hex") + '"';
  return [route, { bytes, type, tag }];
}));

const port = Number(process.argv[2] || "8080");
const server = createServer((request, response) => {
  const method = request.method;
  if (method !== "GET" && method !== "HEAD") {
    response.writeHead(405).end();
    return;
  }
  const resource = files.get(String(request.url).split("?")[0]);
  if (!resource) {
    response.writeHead(404).end();
    return;
  }

  const { bytes, type, tag } = resource;
  const headers = {
    "Content-Type": type, "ETag": tag, "Accept-Ranges": "bytes", "Cache-Control": "no-store, no-transform",
  };
  const revision = request.headers["if-match"];
  if (revision && revision !== tag) {
    response.writeHead(412, headers).end();
    return;
  }
  const rangeHeader = request.headers.range;
  if (!rangeHeader) {
    response.writeHead(200, { ...headers, "Content-Length": bytes.length });
    response.end(method === "HEAD" ? undefined : bytes);
    return;
  }
  const range = /^bytes=(\d+)-(\d+)$/.exec(rangeHeader);
  if (!range || BigInt(range[1]) > BigInt(range[2]) || BigInt(range[2]) >= BigInt(bytes.length)) {
    response.writeHead(416, { ...headers, "Content-Range": "bytes */" + bytes.length }).end();
    return;
  }
  const [start, end] = [Number(range[1]), Number(range[2])];
  const part = bytes.subarray(start, end + 1);
  response.writeHead(206, {
    ...headers, "Content-Range": "bytes " + start + "-" + end + "/" + bytes.length,
    "Content-Length": part.length,
  });
  response.end(method === "HEAD" ? undefined : part);
});

server.listen(port, "127.0.0.1", () => {
  console.log("http://127.0.0.1:" + server.address().port);
});
