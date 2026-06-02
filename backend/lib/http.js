/**
 * http.js — shared fetch-with-retry and small HTML helpers used by the
 * platform scrapers (instagram.js, tiktok.js).
 *
 * Both platforms rate-limit unauthenticated requests from datacenter IPs, so
 * every scrape goes through fetchWithRetry: transient 429 / 5xx / network
 * errors are retried with exponential backoff before giving up.
 */

const SCRAPE_TIMEOUT_MS = 10000;
const BACKOFF_BASE_MS = 600;
const BACKOFF_MAX_MS = 5000;

const MOBILE_UA =
  'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1';

/**
 * Raised when a platform blocks or throttles the request (as opposed to a post
 * that genuinely contains no recipe). Carries a `blocked` flag so the
 * orchestrator can surface a clear, retry-able message to the user.
 */
class BlockedError extends Error {
  constructor(message) {
    super(message);
    this.name = 'BlockedError';
    this.blocked = true;
  }
}

/**
 * fetch() with retry + exponential backoff on 429 / 5xx / network errors.
 * A fresh timeout signal is created per attempt — AbortSignal.timeout() is
 * single-use, so it can't be shared across retries.
 */
async function fetchWithRetry(url, { headers, timeoutMs = SCRAPE_TIMEOUT_MS, attempts = 3, label = 'fetch' }) {
  let lastErr;
  for (let attempt = 1; attempt <= attempts; attempt++) {
    const isLast = attempt === attempts;
    try {
      const res = await fetch(url, { headers, signal: AbortSignal.timeout(timeoutMs) });
      if ((res.status === 429 || res.status >= 500) && !isLast) {
        const delay = retryAfterMs(res.headers.get('retry-after')) ?? backoffDelay(attempt);
        console.warn(`[http] ${label} HTTP ${res.status}; retrying in ${delay}ms (attempt ${attempt}/${attempts})`);
        await sleep(delay);
        continue;
      }
      return res;
    } catch (err) {
      lastErr = err;
      if (isLast) throw err;
      const delay = backoffDelay(attempt);
      const reason = err.name === 'TimeoutError' ? 'timed out' : `error: ${err.message}`;
      console.warn(`[http] ${label} ${reason}; retrying in ${delay}ms (attempt ${attempt}/${attempts})`);
      await sleep(delay);
    }
  }
  throw lastErr; // defensive — loop always returns or throws above
}

/** Exponential backoff with jitter, capped at BACKOFF_MAX_MS. */
function backoffDelay(attempt) {
  const base = Math.min(BACKOFF_BASE_MS * 2 ** (attempt - 1), BACKOFF_MAX_MS);
  return Math.round(base / 2 + Math.random() * (base / 2)); // 50–100% of base
}

/** Parse a Retry-After header (delta-seconds or HTTP date) into milliseconds. */
function retryAfterMs(header) {
  if (!header) return null;
  const seconds = Number(header);
  if (Number.isFinite(seconds)) return Math.min(seconds * 1000, BACKOFF_MAX_MS);
  const dateMs = Date.parse(header);
  if (Number.isFinite(dateMs)) return Math.min(Math.max(dateMs - Date.now(), 0), BACKOFF_MAX_MS);
  return null;
}

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function htmlDecode(str) {
  return str
    .replace(/&amp;/g, '&')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&#39;/g, "'");
}

/** Extract URLs from a caption string. */
function extractURLsFromCaption(caption) {
  if (!caption) return [];
  const urlRegex = /https?:\/\/[^\s"'<>)]+/g;
  return caption.match(urlRegex) || [];
}

module.exports = {
  MOBILE_UA,
  BlockedError,
  fetchWithRetry,
  htmlDecode,
  extractURLsFromCaption,
};
