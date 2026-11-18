import { createHash } from 'node:crypto';
import { lookup } from 'node:dns/promises';
import { BlockList, isIP } from 'node:net';
import { CACHE_SECONDS, InputError, remoteURL } from './recipe.js';

export const MAX_IMAGE = 1.5 * 1024 * 1024;
export const MAX_DOWNLOAD = 5 * 1024 * 1024;
const types = { jpg: 'image/jpeg', png: 'image/png', webp: 'image/webp', gif: 'image/gif' };
const privateIPv4 = new BlockList();
for (const [address, prefix] of [['0.0.0.0', 8], ['10.0.0.0', 8], ['100.64.0.0', 10], ['127.0.0.0', 8],
  ['169.254.0.0', 16], ['172.16.0.0', 12], ['192.0.0.0', 24], ['192.168.0.0', 16],
  ['198.18.0.0', 15], ['224.0.0.0', 4], ['240.0.0.0', 4]]) privateIPv4.addSubnet(address, prefix);
const globalIPv6 = new BlockList();
globalIPv6.addSubnet('2000::', 3, 'ipv6');

// This public endpoint only downloads public images. Validate redirect targets too.
export async function remoteFetch(value, options, download = fetch, resolve = lookup) {
  let url = value;
  for (let redirects = 0; redirects <= 3; redirects++) {
    if (!remoteURL(url)) throw new InputError();
    const hostname = new URL(url).hostname.replace(/^\[|\]$/g, '');
    let addresses;
    if (isIP(hostname)) addresses = [{ address: hostname }];
    else {
      const signal = options.signal;
      signal?.throwIfAborted();
      let aborted;
      try {
        addresses = await Promise.race([
          resolve(hostname, { all: true }),
          new Promise((_, reject) => {
            aborted = () => reject(signal.reason);
            signal?.addEventListener('abort', aborted, { once: true });
          })
        ]);
      } finally { if (aborted) signal?.removeEventListener('abort', aborted); }
    }
    if (!addresses.length || addresses.some(({ address }) => {
      const family = isIP(address);
      return family === 4 ? privateIPv4.check(address) : family !== 6 || !globalIPv6.check(address, 'ipv6');
    })) throw new InputError();
    const response = await download(url, { ...options, redirect: 'manual' });
    if (![301, 302, 303, 307, 308].includes(response.status)) return response;
    await response.body?.cancel();
    const location = response.headers.get('location');
    if (!location) throw new InputError();
    url = new URL(location, url).href;
  }
  throw new InputError();
}
export const validImagePath = path => typeof path === 'string' && /^img\/[A-Za-z0-9_-]{16}\.(jpg|png|webp|gif)$/.test(path);
export const imageType = path => validImagePath(path) ? types[path.split('.').pop()] : null;

function dimensions(width, height) {
  if (!Number.isInteger(width) || !Number.isInteger(height) || width < 1 || height < 1
      || width > 16000 || height > 16000 || width * height > 40000000) throw new InputError();
  return { width, height };
}
export function hostedImage(value) {
  if (!value || !validImagePath(value.path)) throw new InputError();
  return { path: value.path, ...dimensions(value.width, value.height) };
}

// Walk length-delimited JPEG segments; SOF gives dimensions without decoding pixels.
export function jpegSize(bytes) {
  if (bytes.length < 4 || bytes[0] !== 0xff || bytes[1] !== 0xd8) throw new InputError();
  let offset = 2;
  while (offset < bytes.length) {
    if (bytes[offset++] !== 0xff) break;
    while (bytes[offset] === 0xff) offset++;
    const marker = bytes[offset++];
    if (marker === 0xda || marker === 0xd9 || marker === undefined) break;
    if (marker === 0x01 || (marker >= 0xd0 && marker <= 0xd7)) continue;
    if (offset + 2 > bytes.length) break;
    const length = bytes.readUInt16BE(offset);
    if (length < 2 || offset + length > bytes.length) break;
    if ([0xc0, 0xc1, 0xc2, 0xc3, 0xc5, 0xc6, 0xc7, 0xc9, 0xca, 0xcb, 0xcd, 0xce, 0xcf].includes(marker)) {
      if (length < 8 || length !== 8 + 3 * bytes[offset + 7] || !bytes[offset + 7]) throw new InputError();
      return dimensions(bytes.readUInt16BE(offset + 5), bytes.readUInt16BE(offset + 3));
    }
    offset += length;
  }
  throw new InputError();
}

export function decodeImage(value) {
  if (typeof value !== 'string' || !value.length) throw new InputError();
  if (value.length > Math.ceil(MAX_IMAGE / 3) * 4) throw new InputError(413);
  if (value.length % 4 !== 0 || !/^[A-Za-z0-9+/]+={0,2}$/.test(value)) throw new InputError();
  const bytes = Buffer.from(value, 'base64');
  if (bytes.length > MAX_IMAGE) throw new InputError(413);
  if (bytes.toString('base64') !== value) throw new InputError();
  return { bytes, ext: 'jpg', ...jpegSize(bytes) };
}

function inspect(bytes, type) {
  if (type === 'image/jpeg' || type === 'image/jpg') return { bytes, ext: 'jpg', ...jpegSize(bytes) };
  if (type === 'image/png' && bytes.length >= 33 && bytes.subarray(0, 8).equals(Buffer.from('89504e470d0a1a0a', 'hex'))
      && bytes.readUInt32BE(8) === 13 && bytes.toString('ascii', 12, 16) === 'IHDR') {
    return { bytes, ext: 'png', ...dimensions(bytes.readUInt32BE(16), bytes.readUInt32BE(20)) };
  }
  if (type === 'image/gif' && bytes.length >= 13 && ['GIF87a', 'GIF89a'].includes(bytes.toString('ascii', 0, 6))) {
    return { bytes, ext: 'gif', ...dimensions(bytes.readUInt16LE(6), bytes.readUInt16LE(8)) };
  }
  if (type === 'image/webp' && bytes.length >= 30 && bytes.toString('ascii', 0, 4) === 'RIFF' && bytes.toString('ascii', 8, 12) === 'WEBP') {
    const format = bytes.toString('ascii', 12, 16);
    if (format === 'VP8X') return { bytes, ext: 'webp', ...dimensions(1 + bytes.readUIntLE(24, 3), 1 + bytes.readUIntLE(27, 3)) };
    if (format === 'VP8 ' && bytes.subarray(23, 26).equals(Buffer.from([0x9d, 0x01, 0x2a]))) {
      return { bytes, ext: 'webp', ...dimensions(bytes.readUInt16LE(26) & 0x3fff, bytes.readUInt16LE(28) & 0x3fff) };
    }
    if (format === 'VP8L' && bytes[20] === 0x2f) {
      const bits = bytes.readUInt32LE(21);
      return { bytes, ext: 'webp', ...dimensions((bits & 0x3fff) + 1, ((bits >>> 14) & 0x3fff) + 1) };
    }
  }
  throw new InputError();
}

export async function downloadImage(value, download = remoteFetch) {
  const url = remoteURL(value);
  if (!url) return null;
  try {
    const response = await download(url, {
      signal: AbortSignal.timeout(5000), referrerPolicy: 'no-referrer', credentials: 'omit',
      headers: { 'User-Agent': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 Version/18.0 Safari/605.1.15', Accept: 'image/*' }
    });
    const type = response.headers.get('content-type')?.split(';')[0].trim().toLowerCase();
    if (!response.ok || !type?.startsWith('image/') || Number(response.headers.get('content-length')) > MAX_DOWNLOAD) {
      await response.body?.cancel();
      return null;
    }
    const chunks = [];
    let size = 0;
    for await (const chunk of response.body) {
      if ((size += chunk.length) > MAX_DOWNLOAD) throw new InputError(413);
      chunks.push(Buffer.from(chunk));
    }
    return inspect(Buffer.concat(chunks), type);
  } catch { return null; }
}

export async function storeImage(image, store) {
  const hash = createHash('sha256').update(image.bytes).digest('base64url').slice(0, 16);
  const path = `img/${hash}.${image.ext}`;
  await store(path, image.bytes, {
    access: 'public', addRandomSuffix: false, allowOverwrite: true,
    cacheControlMaxAge: CACHE_SECONDS, contentType: types[image.ext]
  });
  return { path, width: image.width, height: image.height };
}
