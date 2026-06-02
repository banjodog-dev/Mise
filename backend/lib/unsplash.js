/**
 * unsplash.js — search for a food photo by recipe title.
 * Uses the Unsplash API (free tier: 50 req/hour).
 */

const UNSPLASH_URL = 'https://api.unsplash.com/search/photos';

/**
 * @param {string} query - recipe title e.g. "Chicken Satay Cucumber Salad"
 * @returns {string|null} image URL (regular size ~1080px) or null
 */
async function searchFoodPhoto(query) {
  if (!process.env.UNSPLASH_ACCESS_KEY) {
    console.warn('[unsplash] No UNSPLASH_ACCESS_KEY set, skipping image search');
    return null;
  }

  try {
    const params = new URLSearchParams({
      query: `${query} food`,
      per_page: 1,
      orientation: 'landscape',
      content_filter: 'high',
    });

    const res = await fetch(`${UNSPLASH_URL}?${params}`, {
      headers: {
        Authorization: `Client-ID ${process.env.UNSPLASH_ACCESS_KEY}`,
      },
      signal: AbortSignal.timeout(8000),
    });

    if (!res.ok) {
      console.warn('[unsplash] API error:', res.status);
      return null;
    }

    const data = await res.json();
    const photo = data.results?.[0];
    if (!photo) {
      console.warn('[unsplash] No results for query:', query);
      return null;
    }

    console.log('[unsplash] Found photo:', photo.id, 'by', photo.user.name);
    return photo.urls.regular;
  } catch (err) {
    console.warn('[unsplash] Search failed:', err.message);
    return null;
  }
}

module.exports = { searchFoodPhoto };
