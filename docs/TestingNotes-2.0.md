# Mise — Testing Notes (v2.0, build 18)

This build bundles everything since 1.9 (build 17): **TikTok import**,
**better transcription of narrated recipes**, a **photo-source menu** with
camera capture, **recipe sharing**, and a **shared-library launch fix**.

> ⚠️ Test on a **real device**, not the simulator. Importing, the camera, the
> share-sheet targets (Messages/Mail/AirDrop), and CloudKit (Production only)
> don't work in the simulator. iCloud must be signed in.

---

## What's new — TestFlight "What to Test"

- **Import from TikTok.** Paste or share a TikTok link (Instagram Reels still
  work too) and Mise builds the recipe.
- **Better narrated-recipe transcription.** Recipes that are *spoken* in the
  video — not written in the caption — fill in more reliably now.
- **Add a photo from the camera.** Editing a recipe → the photo button opens a
  menu: Take Photo, Choose from Library, Remove Photo.
- **Share a recipe.** Open a recipe → tap the share icon (top-right, next to
  Edit). Shares both readable text and a Mise file another Mise user can tap to
  import.
- **Shared-library fix.** If you're on a shared library, the app opens straight
  to it instead of flashing your own library first.

---

## 1. Import from TikTok (and Instagram)

Two entry points: paste a link in Mise (Import / "Import from link"), or use the
**Save to Mise** share sheet from inside the TikTok / Instagram app.

- [ ] Paste a **TikTok** recipe link → Mise imports it with title, ingredients,
      steps, and a cover photo.
- [ ] Share a TikTok post via the system share sheet → **Save to Mise** imports
      the same way.
- [ ] **Instagram Reels** still import correctly (no regression).
- [ ] User-facing copy reads "Instagram or TikTok" wherever a source link is
      mentioned (editor's Source field, import screens).
- [ ] A non-recipe or unreachable link fails gracefully with a readable error,
      not a hang or crash.

## 2. Narrated-recipe transcription

For posts where the method is **spoken in the video** rather than written in the
caption.

- [ ] Import a **narrated Instagram Reel** → ingredients/steps are filled from
      the spoken audio, not just the caption text.
- [ ] The imported recipe is reviewable/editable like any other (fix anything
      the transcription got wrong).
- [ ] Known gap: **TikTok** narration capture is still being finalized on the
      backend — TikTok audio-only recipes may come through incomplete. Caption-
      based TikTok imports are unaffected. Please note which platform a bad
      import came from.

## 3. Photo-source menu (recipe editor)

Open any recipe → Edit (top-right) → the **Photo** section.

- [ ] The photo control is a single button — "Add Photo" (no image) or
      "Change Photo" (has image). Tapping it opens a **menu**, not the picker
      directly.
- [ ] Menu shows **Take Photo**, **Choose from Library**, and — only when a
      photo already exists — **Remove Photo**. The old standalone "Remove Photo"
      link is gone.
- [ ] **Take Photo** opens the camera; first use prompts for camera permission
      ("Mise uses the camera to photograph your dishes."). After capture, the
      shot appears in the editor preview. Save → it's the recipe photo.
- [ ] **Choose from Library** opens the system photo picker; picking an image
      updates the preview. Save persists it.
- [ ] **Remove Photo** clears the preview; after Save the recipe shows the
      placeholder (and the image is removed everywhere, including other devices).
- [ ] **Cancel** in the camera/picker returns to the editor with no change.
- [ ] Edge: a recipe with no camera hardware should simply not show "Take Photo"
      (also why it's hidden in the simulator).

## 4. Recipe sharing (recipe detail)

Open any recipe (view mode).

- [ ] Top-right shows a **single glass pill with two icons**: Share (left) and
      Edit (right) — same pill style as the library screen's header.
- [ ] Tapping **Share** opens the system share sheet carrying **both** a
      `.miserecipe` file and a text version of the recipe.
- [ ] **Share to Messages / Mail:** the message includes readable text — title,
      "Serves N", ingredients, numbered method, and the **Source** URL when the
      recipe has one — plus the `.miserecipe` file attached.
- [ ] Section headings (e.g. "For the sauce") appear in both the ingredients and
      method text when the recipe has them.
- [ ] A recipe **with no source URL** shares fine (no "Source:" line).
- [ ] A recipe **with no photo** shares fine (file just has no embedded image).

## 5. Open a shared recipe in Mise (tap-to-import)

Send a `.miserecipe` to a second device/account (AirDrop, Messages, or Save to
Files then open it). Tester needs Mise installed.

- [ ] Tapping the `.miserecipe` file **launches Mise** and shows an
      **"Add this recipe?"** sheet with the recipe's title.
- [ ] **Add to Library** imports it — recipe appears in the library with its
      photo, ingredients, steps, and category; the source URL is preserved.
- [ ] **Cancel** dismisses without importing.
- [ ] Works both when Mise is **already open** and from a **cold launch** (force-
      quit Mise first, then tap the file).
- [ ] Importing into a **shared library** (if the recipient is on one) adds the
      recipe to the currently-selected library.
- [ ] Fallback path: a recipient who can't use the file still has the **Source
      URL** in the shared text and can re-import via the link.

## 6. Shared-library launch

For testers who are members of a **shared** library.

- [ ] On launch (and after force-quit), the app opens directly to the **shared**
      library if that's what you last had selected — no momentary flash of your
      own library before it swaps.
- [ ] Switching between My Library / Shared Library in Settings still works and
      sticks across relaunches.

## Regression checks

- [ ] Existing recipe editing (title, servings, tags, ingredients, steps,
      category, source) still saves correctly.
- [ ] Back button (top-left) and Edit still behave normally on the detail screen.
- [ ] Library, planner, grocery, and cook mode are unaffected.

## Known limitations

- TikTok **narrated-audio** transcription is still being finalized; caption-based
  imports are fine.
- Re-importing **your own** recipe can create a duplicate (same as the existing
  Settings → Import Library behavior).
- Importing, camera, and real CloudKit sync are device-only; not testable in the
  simulator.
