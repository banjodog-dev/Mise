/**
 * Deprecated. Macros are now estimated by Claude via /api/estimate-macros.
 * This endpoint is retained as a 410 Gone response so any old client builds
 * still get a clear error rather than a 404.
 */

export default function handler(req, res) {
  return res.status(410).json({
    error: 'This endpoint has been removed. Use /api/estimate-macros instead.',
  });
}
