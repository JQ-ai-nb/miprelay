// Exercise the public progressive reader with actual loopback HTTP responses.
// Run after "moon build --target js --release --deny-warn".
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { createServer } from "node:http";
import { once } from "node:events";
import { test } from "node:test";
import { openRemoteTexture } from "../examples/progressive.mjs";

const a = await readFile(new URL("../fixtures/preview.ktx2", import.meta.url));
const b = Buffer.from(a);
// Two valid uncompressed textures with equal lengths and different pixel data.
b[b.length - 1] ^= 0xff;
const last = { offset: String(a.length - 1), length: "1" };

async function withServer(check) {
  const state = { target: "/a", mode: "exact", ranges: [] };
  const server = createServer((req, res) => {
    if (req.url === "/asset") {
      res.writeHead(307, { Location: state.target }).end();
      return;
    }
    const data = req.url === "/b" ? b : a;
    const match = /^bytes=(\d+)-(\d+)$/.exec(req.headers.range || "");
    state.ranges.push([req.url, req.headers.range, req.headers["if-match"]]);
    if (!match || BigInt(match[2]) >= BigInt(data.length)) {
      res.writeHead(416).end();
      return;
    }
    const start = Number(match[1]), end = Number(match[2]);
    const headers = {
      ETag: state.mode === "weak" ? 'W/"1"' : state.mode === "bad-tag" ? '"a b"' : '"1"',
      "Content-Range": `bytes ${start}-${end}/${data.length + (state.mode === "changed-size" ? 1 : 0)}`,
    };
    // Do not rely on Content-Length to detect short or excess chunked bodies.
    res.writeHead(state.mode === "whole" ? 200 : 206, headers);
    let bytes = data.subarray(start, end + 1);
    if (state.mode === "short") bytes = bytes.subarray(0, -1);
    if (state.mode === "extra") bytes = Buffer.concat([bytes, Buffer.from([0])]);
    res.write(bytes.subarray(0, Math.floor(bytes.length / 2)));
    setImmediate(() => res.end(bytes.subarray(Math.floor(bytes.length / 2))));
  });
  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  try {
    await check(state, `http://127.0.0.1:${server.address().port}/asset`);
  } finally {
    const closed = once(server, "close");
    server.close();
    server.closeAllConnections();
    await closed;
  }
}

test("an HTTP redirect must keep the same resource as well as the validator", () => withServer(async (s, url) => {
  const texture = await openRemoteTexture(url);
  assert.deepEqual([...(await texture.read(last))], [a.at(-1)]);
  assert.deepEqual(s.ranges.map(x => x[2]), [undefined, '"1"', '"1"']);
  s.target = "/b";
  await assert.rejects(texture.read(last), /same resource/);
  s.target = "/a";
  assert.deepEqual([...(await texture.read(last))], [a.at(-1)]);
}));

test("invalid spans never issue a range request, and the last valid bytes still match", () => withServer(async (s, url) => {
  const texture = await openRemoteTexture(url);
  const count = s.ranges.length;
  for (const span of [
    { offset: -1, length: 1 }, { offset: 0, length: 0 },
    { offset: BigInt(a.length - 1), length: 2 },
    { offset: Number.MAX_SAFE_INTEGER + 1, length: 1 }, { offset: true, length: 1 },
    { offset: "", length: 1 }, { offset: 0, length: 1.5 },
  ]) await assert.rejects(texture.read(span));
  assert.equal(s.ranges.length, count);
  const bytes = await texture.read({ offset: BigInt(a.length - 257), length: "257" });
  assert.deepEqual(Buffer.from(bytes), a.subarray(-257));
}));

test("a successful range read requires valid headers and the exact body, including its last byte", () => withServer(async (s, url) => {
  s.mode = "bad-tag";
  await assert.rejects(openRemoteTexture(url), /strong ETag/);
  s.mode = "exact";
  const texture = await openRemoteTexture(url);
  for (const [mode, error] of [
    ["whole", /206/], ["changed-size", /strong ETag/], ["weak", /strong ETag/],
    ["short", /ended early/], ["extra", /extra bytes/],
  ]) {
    s.mode = mode;
    await assert.rejects(texture.read(last), error);
  }
  s.mode = "exact";
  assert.deepEqual([...(await texture.read(last))], [a.at(-1)]);
}));
