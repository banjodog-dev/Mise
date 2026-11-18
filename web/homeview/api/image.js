import { get, BlobNotFoundError } from '@vercel/blob';
import { CACHE_SECONDS } from '../lib/recipe.js';
import { imageType, validImagePath } from '../lib/image.js';
import { webHandler } from '../lib/http.js';

export function createImageHandler(read = get) {
  return async (req, res) => {
    res.setHeader('Cache-Control', 'no-store');
    if (req.method !== 'GET' && req.method !== 'HEAD') {
      res.setHeader('Allow', 'GET, HEAD');
      return res.status(405).send('Method not allowed');
    }
    const path = `img/${req.query?.id}`;
    if (!validImagePath(path)) return res.status(404).send('Image not found');
    try {
      const result = await read(path, { access: 'public', abortSignal: AbortSignal.timeout(5000) });
      if (!result) return res.status(404).send('Image not found');
      if (result.statusCode !== 200) throw new Error('Storage unavailable');
      res.setHeader('Content-Type', imageType(path));
      res.setHeader('Cache-Control', `public, max-age=${CACHE_SECONDS}, immutable`);
      if (req.method === 'HEAD') { await result.stream.cancel(); return res.status(200).send(null); }
      return res.status(200).send(result.stream);
    } catch (error) {
      return res.status(error instanceof BlobNotFoundError ? 404 : 503).send('Image unavailable');
    }
  };
}
export default webHandler(createImageHandler());
