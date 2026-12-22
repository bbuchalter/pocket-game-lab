# Pocket Game Lab 0.1 — local runtime security prototype

Pocket Game Lab runs copied HTML, CSS, JavaScript, and locally bundled media on iPhone/iPad.
It is intended to let Cruz play and test his own games without granting another
general-purpose web browser. **This revision is a developer prototype, not a
validated offline sandbox. Do not put it on the Screen Time always-allowed list
until the acceptance procedure below is complete.**

For game authors and coding agents, see the [Game Author Guide](Docs/GAME-AUTHOR-GUIDE.md).

The development build includes a Nearby Play preview. For a two-device test,
import [Melon Rally Nearby](Examples/melon-rally-nearby.html) on both iPhones,
connect to the same Wi-Fi network, and open **Nearby Play** in each player toolbar.
Host on one phone. On the other, tap **Find nearby games** and select the host
label shown on the first phone. Allow local network access when prompted.
Compare the verification numbers on both screens and tap **Numbers match** on
both phones if they agree. Return to the game after pairing.

## Start on your Mac

1. Unzip this archive. Open **GameBox.xcodeproj** in an installed Xcode version
   which supports your phone's iOS version (Cruz's device: iOS 27.2.1).
2. Select the **GameBox** scheme and an iPhone simulator. Build (Command-B).
3. Run tests (Command-U), including the native policy tests, import tests,
   content-rule compilation, and trusted local page integration smoke test.
4. For an actual iPhone, open the GameBox target → Signing & Capabilities.
   Select your existing Apple Developer team and enable automatic signing.
   The app uses `dev.buchalter.pocketgamelab`, and the test target uses
   `dev.buchalter.gamebox.tests`. For physical-device tests, select the same
   team for the test target. No special entitlement or App Group is intended.
5. Connect your iPhone, trust the Mac if requested, enable Developer Mode if
   iOS requires it, select the device and click Run. Use your development
   signing profile. First test on a parent-controlled iPhone if available.
6. In Pocket Game Lab, tap **… → Install bundled demo**, then play Orbit Tap. Next,
   install the **parent network diagnostic** and **extended security diagnostic**
   from the same menu. Perform the checklist in
   [Docs/ACCEPTANCE.md](Docs/ACCEPTANCE.md) with Safari's limit enforced.

The checked-in project targets iOS 17 and later because the persistent named
WebKit data store and proxy APIs are available on recent iOS versions. This
prototype is specifically intended for validation on iOS 27.2.1. Availability,
compilation and runtime behavior still need verification in your Xcode SDK.

### CLI (optional)

```bash
xcodebuild -list -project GameBox.xcodeproj
xcodebuild -project GameBox.xcodeproj -scheme GameBox -showdestinations
xcodebuild -project GameBox.xcodeproj -scheme GameBox \
  -destination 'platform=iOS Simulator,name=YOUR_SIMULATOR_NAME' test
```

Choose a simulator shown by the second command. Do not set code signing
globally off for the physical-device installation.

## Implemented

- A minimal native SwiftUI library, native Files picker, copied project folders,
  full-screen player, reload, and a read-only native console.
- Single HTML files and folders containing root-level `index.html` or
  `index.htm`; local assets and additional HTML pages within the copied game.
- Document-type registration for HTML so iOS can offer to open files with
  Pocket Game Lab. The exact Claude/Files share-sheet behavior needs device testing;
  a dedicated share-extension target is not included yet. If sharing does not
  offer Pocket Game Lab, save to Files and import there.
- A per-game UUID and named persistent `WKWebsiteDataStore`; browser storage
  persistence and separation must be tested on real hardware.
- A native local scheme handler, bounded files/project sizes, symlink rejection,
  exact scheme/host path policy, local content type and byte-range handling.
- Deny-first WebKit content rules, App-Bound Domains, response-header and early
  meta CSP, navigation and UI delegates, a non-forwarding loopback proxy with
  failover disabled, plus supplemental document-start restrictions.
- A trusted preflight page is loaded while all imported files remain locked.
  If the native setup or trusted page fails, the app does not load the game.
- Built-in original multi-file Orbit Tap demo (Canvas, WebGL check, touch,
  audio, local JSON fetch, save state and local navigation).
- The original LocalHTML diagnostic and an extended network/API diagnostic.
- XCTest policy, import, and runtime smoke tests; a host-side structure validator.

## Using open-source JavaScript libraries

Use a JavaScript CDN such as jsDelivr on your development computer to
download a browser build of the library at an exact version. Save it inside
the game's folder, alongside any required assets and license notices. For a
library with module dependencies, bundle them on your development computer
into a browser script that can run with local files.

For example, if you saved the library as `vendor/library.min.js`, reference
it before your own game script in the root `index.html`:

```html
<script defer src="./vendor/library.min.js"></script>
<script defer src="./game.js"></script>
```

Import the whole game folder so Pocket Game Lab copies both scripts and any assets.
Use relative paths for all scripts, styles, fonts, and other assets the
library loads. Choose builds that work without remote services, workers, or
`unsafe-eval`. To upgrade a library, update the local copy and reimport the
folder. Pocket Game Lab serves the imported files from the game's private origin.

## Deliberate constraints for v0.1

UTF-8 HTML only; no ZIP extraction, source editor, external browser, remote
assets, camera/microphone, device motion, workers, frames, remote libraries,
WebRTC, WebTransport, external network exceptions, or JavaScript evaluation
via unsafe-eval. Bundled JavaScript libraries and local files are intended
to work; actual local JSON fetch, ES modules, localStorage, and audio/media
support with a custom scheme need device verification. Audio requires a
user gesture. Each resource is limited to 64 MiB; imports to 256 MiB,
4,096 entries and nesting to 24 levels. Hidden files inside folders are skipped.
Game content is copied by value rather than linked to the original. No account,
analytics, telemetry, native web client, or intentional network upload exists.
File providers (e.g. iCloud Files) can retrieve a parent/user-selected file
during import, before the game is running. The selected project copy is excluded
from device backup where iOS honors the attribute; the OS manages its own WebKit
data store and device backup behavior. No OS-level firewall is implemented.

## Architecture and security

See [Docs/THREAT-MODEL.md](Docs/THREAT-MODEL.md) for the boundaries and
known risks. Do not remove a control just to make a game load. In particular,
do not allow HTTP/S navigations, use Safari for redirects, turn off the proxy
when it fails, or enable arbitrary native JavaScript bridges.

## Development status

Created in a Linux workspace without Xcode or the Swift iOS SDK. The supplied
project has been checked structurally and the embedded scripts parsed, but
Swift compilation, XCTest execution, iOS installation, and real network
isolation have **not** been verified here. Expect the next iteration to address
any SDK/runtime errors. The included generator is optional and uses Python 3's
standard library only; it is not required to open Xcode.

```bash
python3 Tests/validate_source.py
# Only if the Xcode project needs regenerating:
python3 Tests/generate_xcodeproj.py
```

After changing targets, signing, or adding Xcode files, do not regenerate
blindly; the generator would overwrite the checked-in project and signing
edits. Keep a Git commit before regeneration.
