# Pendant iOS app — notes for Claude Code

Read `../docs/APP_SPEC.md` first: it is the source of truth for screens, look, and the API.
The server it talks to is `../app.py` (FastAPI). Don't change server behavior from here
without saying so; if the app needs a new endpoint, add it to `app.py` and the spec.

## Build
- Project is generated: `brew install xcodegen` (once), then `cd ios && xcodegen generate`.
  Edit `project.yml`, never the `.xcodeproj` (it's gitignored).
- Check it builds with:
  `xcodebuild -project Pendant.xcodeproj -scheme Pendant -destination 'generic/platform=iOS Simulator' build`
- Run in the simulator to check screens; push and the QR scanner need a real iPhone.
- Signing: automatic, Michael's team. Set `DEVELOPMENT_TEAM` in `project.yml` once he gives it
  (developer.apple.com > Account, top right).

## TestFlight
1. App Store Connect > Apps > "+" > New App: iOS, name "Pendant" (or similar if taken),
   bundle ID `com.lazzara.pendant`, SKU anything.
2. Bump `CURRENT_PROJECT_VERSION` in `project.yml` for every upload.
3. Xcode > Product > Archive > Distribute App > TestFlight & App Store > Upload.
4. App Store Connect > TestFlight > add Michael as an internal tester. Install from the
   TestFlight app. Internal builds don't need review.

## Rules
- Token and server URL live in the Keychain only. Never print them.
- Swift 6 strict concurrency; @MainActor view models; async/await networking.
- Small files, one view per file, previews with sample data (no network in previews).
- Dark mode only; colors and orb as described in the spec.
