import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { deflateRawSync } from 'node:zlib';
import { BlobNotFoundError } from '@vercel/blob';
import { decodeImage, jpegSize, downloadImage, MAX_IMAGE, MAX_DOWNLOAD } from '../lib/image.js';
import { BASE_URL, recipeID, MAX_BODY } from '../lib/recipe.js';
import { createRecipesHandler } from '../api/recipes.js';
import { createPageHandler } from '../api/page.js';
import { createImageHandler } from '../api/image.js';
import { webHandler } from '../lib/http.js';

const jpeg = (width = 1600, height = 800) => {
  const bytes = Buffer.from('ffd8ffc00011080000000003011100021100031100ffd9', 'hex');
  bytes.writeUInt16BE(height, 7); bytes.writeUInt16BE(width, 9);
  return bytes;
};
const png = () => {
  const bytes = Buffer.alloc(33);
  Buffer.from('89504e470d0a1a0a0000000d49484452', 'hex').copy(bytes);
  bytes.writeUInt32BE(640, 16); bytes.writeUInt32BE(480, 20);
  return bytes;
};
const webp = format => {
  const bytes = Buffer.alloc(30);
  bytes.write('RIFF'); bytes.write('WEBP', 8); bytes.write(format, 12);
  if (format === 'VP8X') { bytes.writeUIntLE(639, 24, 3); bytes.writeUIntLE(479, 27, 3); }
  if (format === 'VP8 ') { Buffer.from([0x9d, 1, 0x2a]).copy(bytes, 23); bytes.writeUInt16LE(640, 26); bytes.writeUInt16LE(480, 28); }
  if (format === 'VP8L') { bytes[20] = 0x2f; bytes.writeUInt32LE(639 | (479 << 14), 21); }
  return bytes;
};
const payload = () => ({ v: 1, t: 'Toast', s: 2, i: 'data:image/jpeg;base64,YQ==', g: [{ x: ['bread'] }], m: [{ x: ['Toast'] }] });
const encoded = p => deflateRawSync(JSON.stringify(p)).toString('base64url');
const imagePath = bytes => `img/${createHash('sha256').update(bytes).digest('base64url').slice(0, 16)}.jpg`;
const post = (handler, p = payload(), img) => webHandler(handler).fetch(new Request(`${BASE_URL}/api/recipes`, {
  method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ r: encoded(p), ...(img !== undefined ? { img } : {}) })
}));
const readBlob = (value, contentType = 'application/json') => ({ statusCode: 200, stream: new Response(value).body, blob: { contentType } });
const offline = async () => { throw new Error('offline'); };

test('JPEG upload validates canonical base64, byte limit, SOF and bounded dimensions', () => {
  assert.deepEqual(jpegSize(jpeg()), { width: 1600, height: 800 });
  const progressive = jpeg(); progressive[3] = 0xc2;
  assert.deepEqual(jpegSize(progressive), { width: 1600, height: 800 });
  const withAPP = Buffer.concat([jpeg().subarray(0, 2), Buffer.from('ffe000040000', 'hex'), jpeg().subarray(2)]);
  assert.equal(jpegSize(withAPP).width, 1600);
  for (const value of ['', 'YQ==', '!!!=', 'AA=A', jpeg().toString('base64') + '\n', null, 5, 'data:image/jpeg;base64,' + jpeg().toString('base64')]) {
    assert.throws(() => decodeImage(value), { status: 400 });
  }
  for (const bytes of [jpeg(0), jpeg(16001), jpeg(10000, 10000), jpeg().subarray(0, 15), Buffer.from('ffd8ffd9', 'hex')]) {
    assert.throws(() => decodeImage(bytes.toString('base64')), { status: 400 });
  }
  const max = Buffer.alloc(MAX_IMAGE); jpeg().copy(max);
  assert.equal(decodeImage(max.toString('base64')).bytes.length, MAX_IMAGE);
  assert.throws(() => decodeImage(Buffer.alloc(MAX_IMAGE + 1).toString('base64')), { status: 413 });
});

test('POST stores hosted JPEG envelope, preserves payload IDs and overwrites pages lacking images', async () => {
  const blobs = new Map(), writes = [];
  const store = async (path, value, options) => { blobs.set(path, value); writes.push({ path, options }); };
  const handler = createRecipesHandler(store, offline);
  const first = await post(handler);
  const firstReply = await first.json();
  assert.equal(first.status, 201);
  const pagePath = `r/${firstReply.id}.json`;
  assert.equal(JSON.parse(blobs.get(pagePath)).image, undefined);
  const bytes = jpeg();
  const second = await post(handler, payload(), bytes.toString('base64'));
  assert.deepEqual(await second.json(), firstReply);
  assert.equal(firstReply.id, recipeID(payload()));
  const record = JSON.parse(blobs.get(pagePath));
  assert.deepEqual(record.image, { path: imagePath(bytes), width: 1600, height: 800 });
  assert.deepEqual(blobs.get(imagePath(bytes)), bytes);
  assert.deepEqual(writes[1].options, { access: 'public', addRandomSuffix: false, allowOverwrite: true, cacheControlMaxAge: 31536000, contentType: 'image/jpeg' });
  assert.equal(writes[2].options.allowOverwrite, true);
  assert.equal((await post(handler, payload(), Buffer.alloc(MAX_IMAGE + 1).toString('base64'))).status, 413);
  assert.equal((await post(handler, payload(), 'invalid')).status, 400);
  assert.ok(MAX_BODY > Math.ceil(MAX_IMAGE / 3) * 4 + 128 * 1024);
});

test('remote fetch uses timeout, no referrer, browser UA and stores JPEG/PNG/WebP/GIF originals', async () => {
  const gif = Buffer.from('4749463839618002e001000000', 'hex');
  for (const [type, bytes, ext] of [['image/jpeg', jpeg(640, 480), 'jpg'], ['image/png', png(), 'png'],
    ...['VP8X', 'VP8 ', 'VP8L'].map(format => ['image/webp', webp(format), 'webp']), ['image/gif', gif, 'gif']]) {
    const writes = [];
    const handler = createRecipesHandler(async (...args) => writes.push(args), async (url, options) => {
      assert.equal(url, 'http://cdn.example/photo');
      assert.ok(options.signal instanceof AbortSignal);
      assert.equal(options.referrerPolicy, 'no-referrer');
      assert.equal(options.credentials, 'omit');
      assert.match(options.headers['User-Agent'], /Mozilla/);
      assert.equal(options.headers.Referer, undefined);
      return new Response(bytes, { headers: { 'Content-Type': type + '; charset=binary' } });
    });
    const res = await post(handler, { ...payload(), i: 'http://cdn.example/photo' });
    assert.equal(res.status, 201);
    assert.equal(writes.length, 2);
    assert.ok(writes[0][0].endsWith('.' + ext));
    assert.equal(writes[0][2].contentType, type);
    assert.deepEqual(writes[0][1], bytes);
    assert.deepEqual(Object.values(JSON.parse(writes[1][1]).image).slice(1), [640, 480]);
  }
});

test('remote errors, oversized streams, non-images and unsupported bytes publish with old fallback', async () => {
  for (const download of [offline,
    async () => { throw new DOMException('Timeout', 'TimeoutError'); },
    async () => new Response('denied', { status: 403 }),
    async () => new Response(jpeg(), { headers: { 'content-type': 'text/html' } }),
    async () => new Response('not an image', { headers: { 'content-type': 'image/jpeg' } }),
    async () => new Response(jpeg(), { headers: { 'content-type': 'image/jpeg', 'content-length': MAX_DOWNLOAD + 1 } }),
    async () => new Response(new ReadableStream({ start(controller) { controller.enqueue(new Uint8Array(MAX_DOWNLOAD)); controller.enqueue(new Uint8Array(1)); controller.close(); } }), { headers: { 'content-type': 'image/jpeg' } }),
    async () => new Response('<svg/>', { headers: { 'content-type': 'image/svg+xml' } })]) {
    const writes = [];
    const res = await post(createRecipesHandler(async (...args) => writes.push(args), download), { ...payload(), i: 'https://cdn.example/expired' });
    assert.equal(res.status, 201);
    assert.equal(writes.length, 1);
    assert.equal(JSON.parse(writes[0][1]).image, undefined);
  }
  assert.equal(await downloadImage('file:///private/image', () => assert.fail('unsafe URL fetched')), null);
  const writes = [];
  const res = await post(createRecipesHandler(async (path, ...rest) => {
    if (path.startsWith('img/')) throw new Error('storage failed');
    writes.push(rest);
  }, async () => new Response(jpeg(), { headers: { 'content-type': 'image/jpeg' } })), { ...payload(), i: 'https://cdn.example/photo' });
  assert.equal(res.status, 201);
  assert.equal(writes.length, 1);
  assert.equal((await post(createRecipesHandler(offline), payload(), jpeg().toString('base64'))).status, 503);
});

test('hosted image is shared by raw JSON-LD, visible image and all image metadata', async () => {
  const p = payload(), id = recipeID(p), path = imagePath(jpeg());
  const record = { payload: p, image: { path, width: 1600, height: 800 } };
  const page = webHandler(createPageHandler(async (_path, options) => {
    assert.equal(options.useCache, false);
    return readBlob(JSON.stringify(record));
  }));
  const response = await page.fetch(new Request(`${BASE_URL}/api/page?id=${id}`));
  assert.equal(response.status, 200);
  assert.equal(response.headers.get('cache-control'), 'public, max-age=0, must-revalidate');
  const html = await response.text();
  const data = JSON.parse(html.match(/id="recipe-data">(.*?)<\/script>/s)[1]);
  assert.deepEqual(data.image, [`${BASE_URL}/${path}`]);
  for (const snippet of [`src="${BASE_URL}/${path}"`, `property="og:image" content="${BASE_URL}/${path}"`,
    'property="og:image:width" content="1600"', 'property="og:image:height" content="800"',
    'property="og:image:type" content="image/jpeg"', 'name="twitter:card" content="summary_large_image"']) assert.ok(html.includes(snippet));
  assert.ok(!html.includes('data:image'));
  for (const record of [{ payload: { ...p, t: 'tampered' } }, { payload: p, image: { path: '../private', width: 1, height: 1 } }]) {
    const invalid = webHandler(createPageHandler(async () => readBlob(JSON.stringify(record))));
    assert.equal((await invalid.fetch(new Request(`${BASE_URL}/api/page?id=${id}`))).status, 503);
  }
});

test('image rewrite streams public bytes with immutable cache and no referrer checks; validates paths', async () => {
  const path = imagePath(jpeg());
  let reads = 0;
  const image = webHandler(createImageHandler(async requested => { reads++; assert.equal(requested, path); return readBlob(jpeg(), 'image/jpeg'); }));
  const url = `${BASE_URL}/api/image?id=${path.slice(4)}`;
  const res = await image.fetch(new Request(url));
  assert.equal(res.status, 200);
  assert.equal(res.headers.get('content-type'), 'image/jpeg');
  assert.equal(res.headers.get('cache-control'), 'public, max-age=31536000, immutable');
  assert.deepEqual(Buffer.from(await res.arrayBuffer()), jpeg());
  const head = await image.fetch(new Request(url, { method: 'HEAD' }));
  assert.equal(head.status, 200); assert.equal(await head.text(), '');
  const before = reads;
  for (const id of ['../private', 'short.jpg', 'a'.repeat(16) + '.svg', path.slice(4) + '\n']) {
    assert.equal((await image.fetch(new Request(`${BASE_URL}/api/image?id=${encodeURIComponent(id)}`))).status, 404);
  }
  assert.equal(reads, before);
  assert.equal((await image.fetch(new Request(url, { method: 'POST' }))).status, 405);
  for (const [read, status] of [[async () => null, 404], [async () => { throw new BlobNotFoundError(); }, 404], [offline, 503]]) {
    const res = await webHandler(createImageHandler(read)).fetch(new Request(url));
    assert.equal(res.status, status); assert.equal(res.headers.get('cache-control'), 'no-store');
  }
});

test('default downloader rejects local/private hosts and redirects before fetching them', async () => {
  const { remoteFetch } = await import('../lib/image.js');
  const options = { signal: AbortSignal.timeout(5000) };
  for (const address of ['127.0.0.1', '10.1.2.3', '192.168.1.1', '169.254.169.254', '100.64.0.1', '::1', 'fc00::1', '::ffff:127.0.0.1']) {
    const host = address.includes(':') ? `[${address}]` : address;
    await assert.rejects(remoteFetch(`http://${host}/photo`, options, () => assert.fail('private host fetched')));
    await assert.rejects(remoteFetch('https://private.example/photo', options, () => assert.fail('private DNS fetched'), async () => [{ address }]));
  }
  let calls = 0;
  await assert.rejects(remoteFetch('https://public.example/photo', options, async (_url, fetchOptions) => {
    calls++;
    assert.equal(fetchOptions.redirect, 'manual');
    return new Response(null, { status: 302, headers: { location: 'http://127.0.0.1/photo' } });
  }, async () => [{ address: '93.184.215.14' } ]));
  assert.equal(calls, 1);
  const result = await remoteFetch('https://public.example/photo', options, async () => new Response('photo'), async () => [{ address: '93.184.215.14' }]);
  assert.equal(await result.text(), 'photo');
});
