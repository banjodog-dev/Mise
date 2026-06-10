/**
 * api/thumbnail.js — fetch the cover image for a recipe's source.
 *
 * POST { url: string } → { imageURL: string }
 *
 * Backs the recipe editor's "Fetch Image" action: caption-only imports have no
 * picture, so the user can pull an image on demand. For Instagram/TikTok posts
 * this is the post's cover frame (a signed CDN link that expires within days —
 * the app downloads the bytes immediately); for a recipe website it's the
 * page's JSON-LD/og:image.
 */

const { platformFor } = require('../lib/platforms');
const { scrapeImageFromURL } = require('../lib/scraper');

const decodeEntities = (str) => str
  ? str.replace(/&amp;/g, '&').replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"')
  : str;

export default async function handler(req, res) {
  if (req.method !== 'POST') {
    return res.status(405).json({ error: 'Method not allowed' });
  }

  const { url } = req.body || {};
  if (!url || typeof url !== 'string') {
    return res.status(400).json({ error: 'Missing or invalid "url" field' });
  }

  // A recipe-site URL (not a supported social platform) → scrape its og:image.
  const platform = platformFor(url);
  if (!platform) {
    try {
      const imageURL = await scrapeImageFromURL(url);
      if (!imageURL) {
        return res.status(404).json({ error: 'No image found on that page' });
      }
      return res.status(200).json({ imageURL: decodeEntities(imageURL) });
    } catch (err) {
      console.warn('[thumbnail] website scrape failed:', err.message);
      return res.status(502).json({
        error: 'Could not fetch an image from that link',
        details: [err.message],
      });
    }
  }

  try {
    const { thumbnailUrl } = await platform.fetchData(url);
    if (!thumbnailUrl) {
      return res.status(404).json({ error: 'No thumbnail found for this post' });
    }
    return res.status(200).json({ imageURL: decodeEntities(thumbnailUrl) });
  } catch (err) {
    console.warn('[thumbnail] failed:', err.message);
    return res.status(502).json({
      error: 'Could not fetch the thumbnail',
      details: [err.message],
    });
  }
}
