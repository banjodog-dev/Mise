import test from 'node:test';
import assert from 'node:assert/strict';
import { deflateRawSync } from 'node:zlib';
import { Readable } from 'node:stream';
import { BlobNotFoundError } from '@vercel/blob';
import { BASE_URL, MAX_BODY, MAX_JSON, canonicalJSON, decodePayload, jsonLD, recipeID, renderRecipe, validID, validatePayload } from '../lib/recipe.js';
import { createRecipesHandler } from '../api/recipes.js';
import { createPageHandler } from '../api/page.js';

const sample = () => ({ v: 1, t: 'Crêpes 🥞', s: 4, d: 'Café favourites', i: 'https://example.com/photo.jpg', u: 'https://example.com/recipe', pt: 'PT15M', ct: 'PT1H', tt: 'PT1H15M', g: [{ h: 'Batter', x: ['200 g flour', '2 eggs'] }, { x: ['butter'] }], m: [{ h: 'Mix', x: ['Whisk', 'Rest'] }, { x: ['Cook'] }] });
const unavailable = async () => { throw new Error('offline'); };
const stored = value => ({ statusCode: 200, stream: Response.json(value).body });
const encode = value => deflateRawSync(Buffer.from(JSON.stringify(value))).toString('base64url');
function response() {
  return { headers: {}, setHeader(key, value) { this.headers[key.toLowerCase()] = value; }, status(code) { this.code = code; return this; }, send(body) { this.body = body; return this; } };
}
const request = value => ({ method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ r: encode(value) }) });

test('render contains complete metadata and content without running JS', () => {
  const p = sample();
  const id = recipeID(p);
  const html = renderRecipe(p, id);
  const match = html.match(/<script type="application\/ld\+json" id="recipe-data">(.*?)<\/script>/s);
  assert.ok(match);
  assert.deepEqual(JSON.parse(match[1]), jsonLD(p, id));
  const data = JSON.parse(match[1]);
  assert.equal(data.url, `${BASE_URL}/r/${id}`);
  assert.equal(data.isBasedOn, p.u);
  assert.equal(data.recipeYield, '4 servings');
  assert.deepEqual(data.image, [p.i]);
  assert.deepEqual(data.recipeInstructions, ['Whisk', 'Rest', 'Cook'].map(text => ({ '@type': 'HowToStep', text })));
  for (const field of ['prepTime', 'cookTime', 'totalTime']) assert.ok(data[field]);
  for (const text of ['<title>Crêpes 🥞</title>', 'name="description"', 'property="og:title"', 'property="og:image"', '<h3>Batter</h3>', '<li>Cook</li>', 'href="/style.css"']) assert.ok(html.includes(text));
  assert.equal((html.match(/<script/g) || []).length, 1);
  assert.ok(!html.includes('src="/app.js"'));
});

test('HTML escaping and script closing text cannot inject markup', () => {
  const attack = '</script><img src=x onerror="alert(1)">&\'';
  const p = sample();
  p.t = p.d = p.g[0].h = p.m[0].x[0] = attack;
  const html = renderRecipe(p, recipeID(p));
  assert.ok(!html.includes(attack));
  assert.ok(html.includes('&lt;/script&gt;&lt;img src=x onerror=&quot;alert(1)&quot;&gt;&amp;&#39;'));
  assert.ok(html.includes('\\u003c/script>'));
  const data = JSON.parse(html.match(/id="recipe-data">(.*?)<\/script>/s)[1]);
  assert.equal(data.name, attack);
});

test('data images are visible only and unsafe image/source protocols are omitted', () => {
  for (const image of ['data:image/jpeg;base64,YQ==', 'http://example.com/photo.jpg', 'javascript:alert(1)', 'https://user:pass@example.com/image']) {
    const p = { ...sample(), i: image, u: 'javascript:alert(1)' };
    const html = renderRecipe(p, recipeID(p));
    assert.ok(!html.includes('og:image'));
    assert.equal(jsonLD(p, recipeID(p)).image, undefined);
    assert.equal(jsonLD(p, recipeID(p)).isBasedOn, undefined);
    assert.equal(html.includes('<img'), image.startsWith('data:'));
    assert.ok(!html.includes('href="javascript:'));
  }
});

test('IDs are exact base64url length and canonical content is idempotent', () => {
  const p = sample();
  const reordered = Object.fromEntries(Object.entries(p).reverse());
  assert.equal(canonicalJSON(p), canonicalJSON(reordered));
  assert.equal(recipeID(p), recipeID(reordered));
  assert.notEqual(recipeID(p), recipeID({ ...p, t: 'Other' }));
  assert.ok(validID(recipeID(p)));
  for (const id of ['', '../abcd123456789', 'a'.repeat(15), 'a'.repeat(17), 'a'.repeat(16) + '\n', 'a'.repeat(15) + '+', ['a'.repeat(16)], null]) {
    assert.equal(validID(id), false);
    assert.throws(() => renderRecipe(p, id));
  }
});

test('payload decode, content validation, string and expansion bounds', () => {
  assert.deepEqual(decodePayload(encode(sample())), validatePayload(sample()));
  for (const patch of [{ v: 2 }, { s: 0 }, { s: 1.5 }, { t: ' ' }, { t: 'a'.repeat(1025) }, { d: null }, { i: 'a'.repeat(24577) }, { g: [] }, { m: [] }, { g: [{ x: [' '] }] }, { m: [{ h: '', x: ['Cook'] }] }, { m: [{ x: ['a'.repeat(32769)] }] }, { g: Array(257).fill({ x: ['a'] }) }, { m: [{ x: Array(2049).fill('a') }] }]) assert.throws(() => decodePayload(encode({ ...sample(), ...patch })));
  for (const r of ['', 'AA', 'a=', '!', 'a', encode('invalid'), deflateRawSync(Buffer.alloc(MAX_JSON + 1)).toString('base64url')]) assert.throws(() => decodePayload(r));
});

test('POST contract stores deterministic public blob with required options', async () => {
  const writes = [];
  const handler = createRecipesHandler(async (...args) => writes.push(args), unavailable);
  const first = await handler(request(sample()), response());
  const second = await handler(request(sample()), response());
  assert.equal(first.code, 201);
  assert.equal(first.body, second.body);
  assert.deepEqual(JSON.parse(first.body), { id: recipeID(sample()), url: `${BASE_URL}/r/${recipeID(sample())}` });
  assert.equal(writes[0][0], `r/${recipeID(sample())}.json`);
  assert.deepEqual(JSON.parse(writes[0][1]), { payload: validatePayload(sample()) });
  assert.deepEqual(writes[0][2], { access: 'public', addRandomSuffix: false, allowOverwrite: true, cacheControlMaxAge: 60, contentType: 'application/json' });
});

test('POST rejects methods, oversized bodies, malformed JSON/payload and storage failure', async () => {
  const handler = createRecipesHandler(async () => { throw new Error('secret must not be returned'); }, unavailable);
  for (const [req, status] of [
    [{ method: 'GET' }, 405],
    [{ ...request(sample()), headers: { 'content-type': 'text/plain' } }, 415],
    [{ ...request(sample()), body: '{' }, 400],
    [{ ...request(sample()), body: JSON.stringify({ r: 'bad' }) }, 400],
    [{ ...request(sample()), body: ' '.repeat(MAX_BODY + 1) }, 413],
    [{ ...request(sample()), headers: { 'content-type': 'application/json', 'content-length': String(MAX_BODY + 1) } }, 413],
    [request(sample()), 503]
  ]) {
    const res = await handler(req, response());
    assert.equal(res.code, status);
    assert.ok(!res.body.includes('secret'));
    assert.equal(res.headers['cache-control'], 'no-store');
  }
  const raw = Readable.from([Buffer.alloc(MAX_BODY), Buffer.alloc(1)]);
  raw.method = 'POST'; raw.headers = { 'content-type': 'application/json' };
  assert.equal((await handler(raw, response())).code, 413);
});

test('GET validates ID before storage, renders hit, caches only successful pages', async () => {
  let reads = 0;
  const handler = createPageHandler(async (path, options) => { reads++; assert.equal(path, `r/${recipeID(sample())}.json`); assert.equal(options.useCache, false); return stored(sample()); });
  const id = recipeID(sample());
  const hit = await handler({ method: 'GET', query: { id } }, response());
  assert.equal(hit.code, 200);
  assert.equal(hit.headers['cache-control'], 'public, max-age=0, must-revalidate');
  assert.ok(hit.body.includes('application/ld+json'));
  const invalid = await handler({ method: 'GET', query: { id: '../invalid' } }, response());
  assert.equal(invalid.code, 404);
  assert.equal(reads, 1);
  assert.equal((await handler({ method: 'POST' }, response())).code, 405);
  const missing = createPageHandler(async () => { throw new BlobNotFoundError(); });
  const res = await missing({ method: 'GET', query: { id } }, response());
  assert.equal(res.code, 404);
  assert.equal(res.headers['cache-control'], 'no-store');
  const bad = createPageHandler(async () => stored({ ...sample(), t: 'Different recipe' }));
  assert.equal((await bad({ method: 'GET', query: { id } }, response())).code, 503);
});

test('Vercel Web Standard entry point bounds exact raw bytes and renders rewritten URLs', async () => {
  const { webHandler } = await import('../lib/http.js');
  const post = webHandler(createRecipesHandler(async () => {}, unavailable));
  const body = JSON.stringify({ r: encode(sample()) });
  const result = await post.fetch(new Request(`${BASE_URL}/api/recipes`, { method: 'POST', headers: { 'content-type': 'application/json' }, body }));
  assert.equal(result.status, 201);
  assert.equal((await result.json()).url, `${BASE_URL}/r/${recipeID(sample())}`);
  const oversized = await post.fetch(new Request(`${BASE_URL}/api/recipes`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: body + ' '.repeat(MAX_BODY) }));
  assert.equal(oversized.status, 413);
  const get = webHandler(createPageHandler(async () => stored(sample())));
  const page = await get.fetch(new Request(`${BASE_URL}/api/page?id=${recipeID(sample())}`));
  assert.equal(page.status, 200);
  assert.ok((await page.text()).includes('application/ld+json'));
  assert.equal((await get.fetch(new Request(`${BASE_URL}/api/page?id=${recipeID(sample())}&id=${recipeID(sample())}`))).status, 404);
});
