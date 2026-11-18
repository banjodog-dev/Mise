import { webHandler } from '../lib/http.js';
import { get, BlobNotFoundError } from '@vercel/blob';
import { notFound, recipeID, renderRecipe, validID } from '../lib/recipe.js';

export function createPageHandler(read = get) {
  return async (req, res) => {
    res.setHeader('Content-Type', 'text/html; charset=utf-8');
    res.setHeader('Cache-Control', 'no-store');
    if (req.method !== 'GET') {
      res.setHeader('Allow', 'GET');
      return res.status(405).send('Method not allowed');
    }
    const id = req.query?.id;
    if (!validID(id)) return res.status(404).send(notFound());
    try {
      const blob = await read(`r/${id}.json`, { access: 'public', useCache: false, abortSignal: AbortSignal.timeout(5000) });
      if (!blob) return res.status(404).send(notFound());
      if (blob.statusCode !== 200) throw new Error('Storage unavailable');
      const stored = await new Response(blob.stream).json();
      // Old records contain the payload itself; new envelopes keep IDs payload-only.
      const payload = stored.payload ?? stored;
      if (recipeID(payload) !== id) throw new Error('Invalid stored recipe');
      const html = renderRecipe(payload, id, stored.image);
      res.setHeader('Cache-Control', 'public, max-age=0, must-revalidate');
      return res.status(200).send(html);
    } catch (error) {
      if (error instanceof BlobNotFoundError) return res.status(404).send(notFound());
      return res.status(503).send('Recipe temporarily unavailable');
    }
  };
}
export default webHandler(createPageHandler());
