import { webHandler } from '../lib/http.js';
import { head, BlobNotFoundError } from '@vercel/blob';
import { CACHE_SECONDS, notFound, recipeID, renderRecipe, validID } from '../lib/recipe.js';

export function createPageHandler(lookup = head, download = fetch) {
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
      const blob = await lookup(`r/${id}.json`);
      const response = await download(blob.url, { signal: AbortSignal.timeout(5000) });
      if (response.status === 404) return res.status(404).send(notFound());
      if (!response.ok) throw new Error('Storage unavailable');
      const payload = await response.json();
      if (recipeID(payload) !== id) throw new Error('Invalid stored recipe');
      const html = renderRecipe(payload, id);
      res.setHeader('Cache-Control', `public, s-maxage=${CACHE_SECONDS}, immutable`);
      return res.status(200).send(html);
    } catch (error) {
      if (error instanceof BlobNotFoundError) return res.status(404).send(notFound());
      return res.status(503).send('Recipe temporarily unavailable');
    }
  };
}
export default webHandler(createPageHandler());
