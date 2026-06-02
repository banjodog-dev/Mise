/**
 * platforms.js — map a post URL to the scraper that handles its host.
 *
 * Keeps the host → fetcher routing in one place so api/import.js and
 * api/thumbnail.js validate and dispatch identically. Both Instagram and
 * TikTok fetchers return the same { caption, videoUrl, thumbnailUrl } shape,
 * so everything downstream (Claude, Whisper, scraper, image handling) is
 * platform-agnostic.
 */

const { fetchInstagramData } = require('./instagram');
const { fetchTikTokData } = require('./tiktok');

/**
 * @param {string} url
 * @returns {{ name: string, fetchData: (url: string) => Promise<object> }|null}
 *   null when the URL is malformed or from an unsupported host.
 */
function platformFor(url) {
  let hostname;
  try {
    hostname = new URL(url).hostname;
  } catch {
    return null;
  }
  if (hostname.includes('tiktok.com')) {
    return { name: 'TikTok', fetchData: fetchTikTokData };
  }
  if (hostname.includes('instagram.com')) {
    return { name: 'Instagram', fetchData: fetchInstagramData };
  }
  return null;
}

module.exports = { platformFor };
