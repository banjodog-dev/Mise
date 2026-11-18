import { InputError, MAX_BODY } from './recipe.js';

// Accept either Vercel's parsed body or a raw Node request, with the same byte limit.
export async function readBody(req) {
  const length = req.headers?.['content-length'];
  if (length && (!/^\d+$/.test(length) || Number(length) > MAX_BODY)) throw new InputError(413);
  let raw;
  if (req.body !== undefined) {
    raw = Buffer.isBuffer(req.body) ? req.body : Buffer.from(typeof req.body === 'string' ? req.body : JSON.stringify(req.body));
  } else {
    const chunks = [];
    let size = 0;
    for await (const chunk of req) {
      const bytes = Buffer.from(chunk);
      if ((size += bytes.length) > MAX_BODY) throw new InputError(413);
      chunks.push(bytes);
    }
    raw = Buffer.concat(chunks);
  }
  if (raw.length > MAX_BODY) throw new InputError(413);
  try { return JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(raw)); }
  catch { throw new InputError(); }
}
export function json(res, status, value) {
  res.setHeader('Content-Type', 'application/json; charset=utf-8');
  res.setHeader('Cache-Control', 'no-store');
  return res.status(status).send(JSON.stringify(value));
}

// Web Standard entry point preserves raw request bytes (including whitespace), so
// Vercel's automatic JSON body parser cannot bypass the 128 KiB wire limit.
export function webHandler(handler) {
  return {
    async fetch(request) {
      const params = new URL(request.url).searchParams;
      const req = {
        method: request.method,
        headers: Object.fromEntries(request.headers),
        query: { id: params.getAll('id').length === 1 ? params.get('id') : null },
        async *[Symbol.asyncIterator]() { if (request.body) yield* request.body; }
      };
      const headers = new Headers();
      const res = {
        code: 200,
        setHeader(key, value) { headers.set(key, value); },
        status(code) { this.code = code; return this; },
        send(body) { return new Response(body, { status: this.code, headers }); }
      };
      return handler(req, res);
    }
  };
}
