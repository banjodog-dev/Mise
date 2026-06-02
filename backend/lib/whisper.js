/**
 * whisper.js — transcribe a media URL (audio or video) via OpenAI Whisper.
 */

const WHISPER_URL = 'https://api.openai.com/v1/audio/transcriptions';

/**
 * Download the media at mediaUrl and transcribe it with Whisper.
 * @param {string} mediaUrl
 * @param {string} [filename='reel.mp4'] - sets the format Whisper infers from
 *   the extension. Cobalt audio is an .mp3; the native scrape path is an .mp4.
 * @returns {string} transcript text
 */
async function transcribeMedia(mediaUrl, filename = 'reel.mp4') {
  if (!process.env.OPENAI_API_KEY) {
    throw new Error('OPENAI_API_KEY environment variable not set');
  }

  // Download the media (audio is ~1MB; a full reel video is < 90MB).
  console.log('[whisper] Downloading media:', mediaUrl.slice(0, 80));
  const mediaRes = await fetch(mediaUrl, {
    signal: AbortSignal.timeout(45000),
  });
  if (!mediaRes.ok) throw new Error(`Media download failed: HTTP ${mediaRes.status}`);

  const buffer = await mediaRes.arrayBuffer();

  // Whisper detects the format from the filename extension, so pass the
  // real name (…audio.mp3 / …reel.mp4) rather than forcing a mime type.
  const form = new FormData();
  form.append('file', new Blob([buffer]), filename);
  form.append('model', 'whisper-1');
  form.append('response_format', 'text');

  console.log('[whisper] Sending to Whisper API…');
  const res = await fetch(WHISPER_URL, {
    method: 'POST',
    headers: { Authorization: `Bearer ${process.env.OPENAI_API_KEY}` },
    body: form,
    signal: AbortSignal.timeout(60000),
  });

  if (!res.ok) {
    const body = await res.text();
    throw new Error(`Whisper API error ${res.status}: ${body}`);
  }

  const transcript = await res.text();
  console.log('[whisper] Transcript length:', transcript.length);
  return transcript;
}

module.exports = { transcribeMedia };
