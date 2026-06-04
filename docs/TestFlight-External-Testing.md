# Mise — TestFlight External Testing Prep (1.0.1, build 2)

Everything needed to send build **1.0.1 (2)** to external testers, with
copy-paste-ready text for each App Store Connect field. External testing
requires a one-time **Beta App Review** (~24–48h) before invites go live, so
the fields below must be filled before you submit.

Key facts pulled from the project:

| | |
|---|---|
| App name | Mise |
| Bundle ID | `com.banjodog.mise` |
| Version / build | 1.0.1 (2) |
| Min iOS | **26.2** (see flag below) |
| Storage | User's own iCloud (CloudKit) — no accounts, no login |
| Backend | `mise-vert.vercel.app` (recipe import, AI tagging, grocery sort, stock images) |
| Privacy policy | https://mise-vert.vercel.app/privacy |
| Support / feedback email | banjodogdev@outlook.com |

---

## 0. Pre-flight checklist (fix/verify before uploading)

- [x] **Display name is `Mise`.** Set in project build settings
      (`INFOPLIST_KEY_CFBundleDisplayName`, Debug + Release) — testers see "Mise"
      under the icon.
- [x] **Minimum iOS is 26.2 (intentional).** The UI is built on iOS 26 Liquid
      Glass APIs (`glassEffect`, `safeAreaBar`, `tabBarMinimizeBehavior`) with no
      pre-26 fallbacks, so this is a hard floor — testers must be on iOS 26.2+ to
      install. Choose testers with eligible devices.
- [ ] **Deploy the CloudKit schema to Production.** External TestFlight uses the
      **Production** CloudKit environment, not Development. In CloudKit Console →
      your container → **Deploy Schema Changes to Production**. Without this,
      testers get an empty/broken library. (This is the #1 gotcha in `README.md`.)
- [ ] **Backend is live and reachable** at `https://mise-vert.vercel.app` (and on
      Vercel Pro for the 60s import timeout). Import, AI tags, and grocery sort
      all fail silently without it.
- [ ] **Export compliance is already declared** — `ITSAppUsesNonExemptEncryption
      = NO` in `Mise/Info.plist` and build settings, so App Store Connect won't
      prompt per build. (Details in §5.)
- [ ] Build **1.0.1 (2)** archived and uploaded via Xcode → Organizer (or
      `xcodebuild archive` + `xcrun altool`/Transporter), and showing in
      App Store Connect → TestFlight.
- [ ] App icon present (no missing-icon upload rejection).

---

## 1. Test Information (App Store Connect → TestFlight → Test Information)

Shared across all builds. **Privacy Policy URL is required** for external testing.

**Feedback Email**
```
banjodogdev@outlook.com
```

**Marketing URL** *(optional)*
```
https://mise-vert.vercel.app/privacy
```
*(No marketing site exists yet; leave blank or point at the privacy page.)*

**Privacy Policy URL** *(required for external)*
```
https://mise-vert.vercel.app/privacy
```

**Beta App Description** *(shown to testers; ~4000 char max)*
```
Mise turns the recipes you find online into a clean, cookable library.

Share or paste a link from Instagram, TikTok, or any recipe site and Mise
extracts the title, ingredients, steps, and nutrition automatically — no
copy-pasting. Organize with categories and tags, plan your week, and build a
grocery list that sorts itself by supermarket aisle. Add your own photos, rate
what you cook, and share a synced recipe library with a partner.

Your data lives in your own iCloud account. No accounts to create, no ads, no
tracking. Recipes, groceries, and meal plans sync across your devices through
iCloud.

What to try first:
• Import a recipe — paste a link, or use the "Save to Mise" share sheet from
  Instagram or TikTok.
• Tap "Suggest tags" and "Sort with AI" on your grocery list.
• Plan a couple of meals and check the auto-generated grocery list.
• Share your library with another iCloud user from Settings.

This is a beta — please send feedback (and a screenshot) when something looks
off, especially imports that come out wrong. Note which app/site the link came
from so we can reproduce it.
```

---

## 2. Beta App Review Information

App Store Connect → TestFlight → Test Information → **App Review Information**.
This is what Apple's beta reviewer reads.

**Sign-in required:** **No** — toggle OFF. Mise has no login; it uses the
device's own iCloud account. No demo account needed.

**Contact information** *(fill in — required)*
```
First name:  __________
Last name:   __________
Phone:       __________
Email:       banjodogdev@outlook.com
```

**Review Notes** *(copy-paste)*
```
Mise has no user accounts or login. All recipe, grocery, and meal-plan data is
stored in the tester's own private iCloud (CloudKit). To test:

1. The device must be signed into iCloud with iCloud Drive enabled. No demo
   account is needed — the reviewer's own iCloud is used.
2. To import a recipe, open the Import tab and paste any public recipe URL
   (e.g. an Instagram, TikTok, or recipe-website link), or use the system Share
   sheet from those apps and choose "Save to Mise." The recipe's title,
   ingredients, steps, and nutrition are extracted automatically.
3. AI features (tag suggestions, "Sort with AI" grocery categorization, macro
   estimates) and recipe import call our backend at https://mise-vert.vercel.app,
   which forwards text to Anthropic / OpenAI / Unsplash and returns the result.
   No personal data, identifiers, or accounts are involved.
4. iCloud library sharing (Settings → Share Library) needs two iCloud accounts;
   single-account testing of all other features works without it.

Privacy policy: https://mise-vert.vercel.app/privacy
Camera and Photos permissions are used only to attach a photo to a recipe.
```

---

## 3. App Privacy ("nutrition label")

App Store Connect → your app → **App Privacy**. Required before the app can pass
review. Recommended answers derived from the existing privacy policy — review
and confirm, this is product/compliance judgment, not legal advice.

**Tracking:** **No** — the app does no tracking, no ads, no analytics SDKs, no
IDFA (matches `PrivacyInfo.xcprivacy`: `NSPrivacyTracking = false`).

**Data NOT to declare:**
- Recipes, photos, categories, groceries, meal plans live only in the user's
  **private CloudKit database**, which you can't access — Apple explicitly says
  data stored solely in the user's private iCloud is **not** "collected."

**Data to declare** — the only data that leaves the device goes to the import/AI
backend:

| Data type | Collected? | Linked to identity? | Tracking? | Purpose |
|---|---|---|---|---|
| **Other User Content** (recipe URLs/text, ingredient names sent for import & AI) | Yes | No | No | App Functionality |

**Judgment call — Vercel server logs:** the backend's host (Vercel) keeps
standard request logs (IP address, timestamp, route), as stated in the privacy
policy. Standard server logs not linked to user identity and used only to run
the service are commonly left undeclared, but if you want to be conservative,
add **Identifiers → Coarse data / IP** as *Used for App Functionality, Not
Linked, Not Tracking*. Your call.

Everything else (Health, Location, Contacts, Browsing, Financial, etc.):
**Not collected.**

---

## 4. External group + invites

App Store Connect → TestFlight → **External Testing → (+) Create Group**.

1. Name the group, e.g. **"Beta — Friends & Family."**
2. Add the build **1.0.1 (2)** to the group.
3. Add testers, either way:
   - **By email** — add tester emails (they get an invite to the TestFlight app).
   - **Public link** — enable to share one invite URL (cap up to 10,000 testers).
4. Add the **"What to Test"** note (next section) — it's per-build.
5. Submit the build for **Beta App Review**. Once approved, invites go out and
   testers install via the **TestFlight** app.

Limits: up to **10,000** external testers; builds expire **90 days** after upload.

---

## 5. Export compliance (encryption)

Already handled — no action per build.

- `ITSAppUsesNonExemptEncryption = NO` is set in `Mise/Info.plist` and the
  project build settings, so App Store Connect won't ask the encryption question
  on each upload.
- This is correct as long as the app uses only standard
  encryption — HTTPS/TLS for the backend and Apple's CloudKit — and adds no
  custom/proprietary cryptography. Mise qualifies for the standard exemption.

---

## 6. Build-specific "What to Test" — 1.0.1 (2)

Paste into the build's **What to Test** field. (For broader feature regression
passes, see `docs/TestingNotes-2.0.md`.)

```
First external build. Please exercise the core flow end-to-end and report
anything that looks wrong — include the source link and which app it came from.

What to test
• Import a recipe by pasting a link (Instagram, TikTok, or any recipe site),
  and via the "Save to Mise" share sheet from those apps. Title, ingredients,
  steps, and nutrition should fill in automatically.
• Tag suggestions, macro estimates, and "Sort with AI" on the grocery list.
• Meal planning and the auto-built grocery list.
• iCloud sync: add a recipe on one device, confirm it appears on another signed
  into the same iCloud account.
• Sharing a library with another iCloud user (Settings → Share Library).

Fixed in this build
• Tablespoon amounts now display as "Tbsp." Recipes you imported earlier are
  updated automatically the first time this build syncs — open a recipe that
  used "tbsp" and confirm it now reads "Tbsp."

Notes
• Test on a real device — import, camera, the share sheet, and iCloud sync don't
  work in the Simulator. Make sure you're signed into iCloud.
```

---

## Quick status

- [x] Build number incremented → **1.0.1 (2)**
- [x] Export compliance declared (`ITSAppUsesNonExemptEncryption = NO`)
- [x] Privacy policy hosted → `/privacy`
- [x] Display name set to `Mise`
- [x] Min iOS 26.2 confirmed (kept — built on iOS 26 Liquid Glass)
- [ ] CloudKit schema deployed to **Production**
- [ ] Beta App Review contact name + phone filled in
- [ ] App Privacy questionnaire submitted
- [ ] Build uploaded, external group created, submitted for Beta App Review
