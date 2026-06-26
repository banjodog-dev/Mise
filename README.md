# Mise — iPhone Recipe App

Import Instagram recipes, calculate macros, share with a partner via CloudKit.

---

## Project structure

```
Mise/
├── Mise/                  iOS app (SwiftUI)
│   ├── Models/            Recipe, Category, MacroSummary
│   ├── ViewModels/        Library, Detail, Import, Category VMs
│   ├── Views/             Library, Detail, Edit, Import, Categories, Macros, Settings
│   ├── Services/          CloudKitService, ImportService, NutritionService
│   └── ShareExtension/    ShareViewController + ShareImportView
└── backend/               Vercel serverless functions
    ├── api/import.js      3-tier Instagram orchestrator
    ├── api/nutrition.js   Nutritionix proxy
    └── lib/               claude.js, instagram.js, whisper.js, scraper.js
```

---

## Xcode setup (required — can't be done in code)

### 1. Create the Xcode project

1. **File → New → Project** → iOS → App
   - Product name: `Mise`
   - Bundle identifier: `com.banjodog.mise`
   - Interface: SwiftUI
   - Language: Swift
2. Add all files from `Mise/` into the project navigator.

### 2. Main App target — Signing & Capabilities

- **iCloud** → enable CloudKit → container: `iCloud.com.banjodog.mise`
- **Push Notifications** → add capability
- **App Groups** → add `group.com.banjodog.mise`
- **Background Modes** → check "Remote notifications"
- Set **Entitlements file** to `Mise.entitlements`

### 3. Share Extension target

1. **File → New → Target** → Share Extension
   - Product name: `ShareExtension`
   - Bundle ID: `com.banjodog.mise.ShareExtension`
2. Delete the auto-generated `ShareViewController.swift` and add `Mise/ShareExtension/ShareViewController.swift` and `ShareImportView.swift`.
3. In **Signing & Capabilities**:
   - iCloud → same container `iCloud.com.banjodog.mise`
   - App Groups → `group.com.banjodog.mise`
4. Set **Entitlements file** to `ShareExtension.entitlements`
5. In **Info.plist** for the extension, replace `NSExtensionPrincipalClass` value with `$(PRODUCT_MODULE_NAME).ShareViewController` and remove the storyboard entry if using code-only UI.

> **Memory limit**: Keep linked frameworks minimal in the extension. Don't link frameworks the extension doesn't need — the 120MB limit is strict.

### 4. Shared files between targets

The extension needs these files compiled into it (tick both targets in File Inspector):
- `Models/Recipe.swift`
- `Models/Category.swift`
- `Models/MacroSummary.swift`
- `Services/CloudKitService.swift`
- `Services/ImportService.swift`
- `Views/LibraryView.swift` (for `Color(hex:)`)

Or extract shared code into a local Swift Package.

---

## Backend setup (Vercel)

```bash
cd backend
cp .env.example .env.local
# Fill in your API keys in .env.local

npm install
vercel dev          # local testing on http://localhost:3000
vercel --prod       # deploy

# After deploy, set env vars in Vercel dashboard:
#   ANTHROPIC_API_KEY, OPENAI_API_KEY, NUTRITIONIX_APP_ID, NUTRITIONIX_APP_KEY
```

**You need Vercel Pro** — the audio tier (Whisper) can take ~30s; Hobby has a 10s limit.

### Test with curl

```bash
# Test import (caption tier)
curl -X POST https://mise-vert.vercel.app/api/import \
  -H 'Content-Type: application/json' \
  -d '{"url": "https://www.instagram.com/p/EXAMPLE/"}'

# Test nutrition
curl -X POST https://mise-vert.vercel.app/api/nutrition \
  -H 'Content-Type: application/json' \
  -d '{"ingredients": [{"name": "chicken breast", "quantity": 200, "unit": "g"}]}'
```

### Set the API URL in the iOS app

Add an Xcode build setting or scheme environment variable:
```
MISE_API_URL = https://mise-vert.vercel.app
```
Or update the hardcoded fallback in `ImportService.swift`, `GroceryService.swift`, and `RecipeDetailViewModel.swift`.

---

## CloudKit sharing flow

### Owner's device

1. Open Settings tab → "Share library"
2. The app creates a `CKShare` for the `MiseSharedZone` zone.
3. `UICloudSharingController` opens — invite a participant by iCloud email.
4. The participant gets an email with an "Accept" link.

### Participant's device

1. Tapping the email link opens the app (universal link).
2. The app calls `CKContainer.accept(_:)` with the share metadata.
3. `CloudKitService.isShared` flips to `true`.
4. All reads go to `sharedCloudDatabase` using the zone from the share.

> **Important**: Deploy your CloudKit schema to Production (CloudKit Dashboard → Deploy to Production) before a participant gets a build. Development schema is not visible to other users.

---

## Build phases (recommended order)

| Phase | What |
|-------|------|
| 1 | Models + CloudKitService — verify zone creation in CloudKit Dashboard |
| 2 | Backend — test all tiers with curl before touching iOS |
| 3 | ImportService + NutritionService |
| 4 | Core views with mock data |
| 5 | Wire ViewModels to CloudKit — test sync on two simulators |
| 6 | Share Extension target |
| 7 | CloudKit sharing (needs two real Apple IDs on device) |
| 8 | Category management + polish |

---

## Gotchas

- **Instagram scraping breaks** — Instagram blocks the direct HTML scrape from Vercel's datacenter IP, so the caption/cover come from the ScrapeCreators managed API (`SCRAPECREATORS_API_KEY`, see `lib/instagram.js`). The direct scrape remains as a no-key fallback that only works from a residential IP (local dev). Log which tier succeeds.
- **CKRecord field limit**: 1 MB/field. Ingredients/steps stored as JSON Data (not nested records). Images use `CKAsset`.
- **The participant's zone ID** must come from the `CKShare`, not `CKCurrentUserDefaultName`.
- **Vercel Pro** required for 60s function timeout.
- **Deploy to Production** in CloudKit Dashboard before sharing.
