import { put } from '@vercel/blob';
import { InputError, decodePayload, pageURL, recipeID } from '../lib/recipe.js';
import { decodeImage, downloadImage, remoteFetch, storeImage } from '../lib/image.js';
import { json, readBody, webHandler } from '../lib/http.js';

export function createRecipesHandler(store = put, download = remoteFetch) {
  return async (req, res) => {
    if (req.method !== 'POST') {
      res.setHeader('Allow', 'POST');
      return json(res, 405, { error: 'Method not allowed' });
    }
    try {
      if (!/^application\/json(?:\s*;|$)/i.test(req.headers?.['content-type'] || '')) return json(res, 415, { error: 'Expected application/json' });
      const body = await readBody(req);
      const payload = decodePayload(body?.r);
      const id = recipeID(payload);
      let image;
      if (body.img !== undefined) image = await storeImage(decodeImage(body.img), store);
      else {
        // Unreliable social CDN links must never prevent publishing the recipe.
        try {
          const remote = await downloadImage(payload.i, download);
          if (remote) image = await storeImage(remote, store);
        } catch { /* Keep the existing visible/metadata fallback. */ }
      }
      await store(`r/${id}.json`, JSON.stringify({ payload, ...(image ? { image } : {}) }), {
        access: 'public', addRandomSuffix: false, allowOverwrite: true,
        cacheControlMaxAge: 60, contentType: 'application/json'
      });
      return json(res, 201, { id, url: pageURL(id) });
    } catch (error) {
      // Never log request content, recipe data or storage credentials.
      return json(res, error instanceof InputError ? error.status : 503, { error: error instanceof InputError ? 'Invalid recipe' : 'Recipe storage unavailable' });
    }
  };
}
export default webHandler(createRecipesHandler());
