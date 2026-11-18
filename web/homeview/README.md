A buildless recipe page for Safari and HomeView; deploy this directory as the Vercel project root.

Links keep the existing `#r=` format: unpadded base64url of raw-deflated UTF-8 JSON (v/t/d/i/s/u/g/m/pt/ct/tt); group keys are h/x. An optional `#j=` variant accepts uncompressed base64url UTF-8 JSON. Links are limited to 60,000 characters; inflated JSON is bounded to 2 MiB.

`inflate.js` vendors tiny-inflate (MIT; full notice in the file), adapted for a classic browser script with bounded input/output and malformed-stream checks. Both scripts run synchronously at the end of the body. Recipe JSON-LD, title, and HTTPS og:image metadata exist during parsing, before DOMContentLoaded. Instructions are always flat HowToStep entries; headings remain in the visible page. This matches the working page shape at https://itsdinnertimeapp.com/cook/; real HomeView detection still needs a device retest after deployment. Hash changes reload the page so Safari can detect a new recipe.

The app verifies a stored HTTPS image (upgrading HTTP), then asks the existing `/api/thumbnail` endpoint and verifies its result. Networking shares a four-second budget. If neither works, a local/displayed image becomes a JPEG data URL of at most 24 KiB and 480 pixels on its long edge. Data images appear only on the page, not in JSON-LD or og:image. Optional images are dropped if needed to fit the link limit; image load failures remove the entire figure. Images are requested without a referrer. CSP continues to use `script-src 'self'` and `img-src https: data:`.

Deployed URL: https://mise-homeview.vercel.app/ (deployment is managed separately).

Run `node web/homeview/test/*.mjs` from the repository root for the synchronous inflate checks. Run `node web/homeview/test/roundtrip.mjs --sample > web/homeview/test/sample-url.txt` to regenerate the fixture. MiseTests also runs these shipped assets in iOS WebKit with the Vercel CSP, capturing metadata at DOMContentLoaded and checking real image decode failures.
