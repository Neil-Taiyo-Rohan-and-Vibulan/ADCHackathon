# Team setup (no Claude needed)

1. Install Xcode from the App Store and open it once. Accept the license, then install the iOS platform (Settings → Components).
2. Clone the repo and switch to the working branch:
   - `git clone https://github.com/Neil-Taiyo-Rohan-and-Vibulan/ADCHackathon.git`
   - `git switch feature/phase0-foundation`
3. Set up signing:
   - `cp Config/Signing.local.xcconfig.example Config/Signing.local.xcconfig`
   - Set your `DEVELOPMENT_TEAM` (Xcode → Settings → Accounts → your Apple ID → Team ID).
   - Set a unique `PRODUCT_BUNDLE_IDENTIFIER`, e.g. `edu.umd.terpfinder.yourname`.
   - This file is git-ignored, so never commit it.
4. Run the tests with `./scripts/test.sh`.
5. Install on your iPhone:
   - Plug in the phone and tap **Trust** on the phone.
   - On the phone, turn on Settings → Privacy & Security → Developer Mode (then restart).
   - Open `TerpFinder.xcodeproj`, pick your phone as the run destination, and press ▶.
   - The first time, also go to Settings → General → VPN & Device Management and trust your developer certificate.
   - A free Apple ID (Personal Team) build expires after 7 days. Press Run again to reinstall.

## Contributing
- Work on your own branch, open a PR, and have someone review it. Nobody merges to `main` alone.
- Only the integration owner edits `TerpFinder.xcodeproj`. Ask them to add new files to the target.
- Never commit API keys, team IDs, `.worldmap` files or raw captures.
