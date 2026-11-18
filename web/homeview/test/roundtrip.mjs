import { deflateRawSync, constants } from "node:zlib";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import vm from "node:vm";
import test from "node:test";

const inflate = vm.runInNewContext(readFileSync(new URL("../inflate.js", import.meta.url), "utf8") + ";inflateRaw");
const payload = {
  v: 1, t: "Crêpes 🥞", d: "A little café favourite.", i: "https://example.com/crepes.jpg", s: 4,
  u: "https://example.com/crepes",
  g: [{ h: "Batter", x: ["200 g flour", "2 eggs", "250 ml milk"] }, { x: ["butter"] }],
  m: [{ h: "Batter", x: ["Whisk everything together.", "Rest for 15 minutes."] }, { h: "Cook", x: ["Cook until golden — enjoy!"] }],
  pt: "PT15M", ct: "PT1H", tt: "PT1H15M"
};
const bytes = Buffer.from(JSON.stringify(payload));
if (process.argv.includes("--sample")) {
  process.stdout.write(`https://mise-homeview.vercel.app/#r=${deflateRawSync(bytes).toString("base64url")}\n`);
} else {
  for (const [name, options] of [["dynamic Huffman", {}], ["fixed Huffman", { strategy: constants.Z_FIXED }], ["stored blocks", { level: 0 }]]) {
    test(`synchronous inflate round trip: ${name} and Unicode`, () => {
      const result = inflate(deflateRawSync(bytes, options));
      assert.equal(typeof result.then, "undefined");
      assert.deepEqual(JSON.parse(Buffer.from(result).toString("utf8")), payload);
    });
  }
  test("50 KB Unicode recipe with each block encoding", () => {
    const large = Buffer.from(JSON.stringify({ ...payload, d: "日本語 café 🥞 — ".repeat(2100) }));
    assert.ok(large.length > 50_000);
    for (const options of [{}, { level: 0 }, { strategy: constants.Z_FIXED }]) {
      assert.deepEqual(Buffer.from(inflate(deflateRawSync(large, options))), large);
    }
  });
  test("Swift-compatible saved link fixture", () => {
    const sample = readFileSync(new URL("./sample-url.txt", import.meta.url), "utf8").trim();
    const compressed = Buffer.from(new URL(sample).hash.slice(3), "base64url");
    assert.deepEqual(JSON.parse(Buffer.from(inflate(compressed)).toString("utf8")), payload);
  });
  test("malformed and truncated deflate rejected synchronously", () => {
    for (const invalid of [Buffer.alloc(0), Buffer.from([7]), Buffer.from([0, 1, 0, 0, 0]),
      Buffer.from([3, 2, 0])]) assert.throws(() => inflate(invalid));
    const compressed = deflateRawSync(bytes);
    for (let length = 0; length < compressed.length; length++) {
      assert.throws(() => inflate(compressed.subarray(0, length)));
    }
  });
  test("decompression size bounded for untrusted links", () => {
    assert.throws(() => inflate(deflateRawSync(Buffer.alloc(2 * 1024 * 1024 + 1))));
  });
  test("classic scripts follow markup with no async, module or defer", () => {
    const html = readFileSync(new URL("../index.html", import.meta.url), "utf8");
    assert.match(html, /<main[\s\S]*<script src="inflate.js"><\/script>\s*<script src="app.js"><\/script>\s*<\/body>/);
    const app = readFileSync(new URL("../app.js", import.meta.url), "utf8");
    assert.doesNotMatch(app, /\basync\b|\bawait\b|DecompressionStream/);
    assert.match(app, /"hashchange", \(\) => location.reload\(\)/);
  });
}
