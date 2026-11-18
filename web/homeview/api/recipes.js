import { put } from '@vercel/blob';
import { CACHE_SECONDS, InputError, canonicalJSON, decodePayload, pageURL, recipeID } from '../lib/recipe.js';
import { json, readBody, webHandler } from '../lib/http.js';

export function createRecipesHandler(store = put) {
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
      await store(`r/${id}.json`, canonicalJSON(payload), {
        access: 'public', addRandomSuffix: false, allowOverwrite: true,
        cacheControlMaxAge: CACHE_SECONDS, contentType: 'application/json'
      });
      return json(res, 201, { id, url: pageURL(id) });
    } catch (error) {
      // Never log request content, recipe data or storage credentials.
      return json(res, error instanceof InputError ? error.status : 503, { error: error instanceof InputError ? 'Invalid recipe' : 'Recipe storage unavailable' });
    }
  };
}
export default webHandler(createRecipesHandler());
