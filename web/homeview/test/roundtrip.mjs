import { deflateRawSync, inflateRawSync } from "node:zlib";
import assert from "node:assert/strict";

const payload = {
  v: 1, t: "Crêpes 🥞", d: "A little café favourite.", i: "https://example.com/crepes.jpg", s: 4,
  u: "https://example.com/crepes",
  g: [{ h: "Batter", x: ["200 g flour", "2 eggs", "250 ml milk"] }, { x: ["butter"] }],
  m: [{ h: "Batter", x: ["Whisk everything together.", "Rest for 15 minutes."] }, { h: "Cook", x: ["Cook until golden — enjoy!"] }],
  pt: "PT15M", ct: "PT1H", tt: "PT1H15M"
};
const encoded = deflateRawSync(Buffer.from(JSON.stringify(payload))).toString("base64url");
assert.deepEqual(JSON.parse(inflateRawSync(Buffer.from(encoded, "base64url"))), payload);
process.stdout.write(`https://mise-homeview.vercel.app/#r=${encoded}\n`);
