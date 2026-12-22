# Parent acceptance checklist (iOS 27.2.1)

**Status: not executed on iOS.** Record the actual device and build number.
Every test below is for parent/developer supervised validation. Do not make
Pocket Game Lab always-allowed yet.

## Phase A — build and local compatibility

- [ ] Open Xcode project and build in Simulator.
- [ ] Run XCTest suite: URL policy, path traversal, symlinks, byte ranges,
  import/copy/isolation, content-rule compilation, and trusted startup smoke.
- [ ] Sign and install on test iPhone (ideally a parent device first).
- [ ] Open the bundled Orbit Tap demo: separate CSS/JS, moving target, pointer
  events, Canvas, WebGL, local JSON fetch and sound button. Record failures.
- [ ] Play and set a high score. Quit app, relaunch, and reopen same game;
  score survives, without another game's saved values.
- [ ] Import a second copy; its high score does not inherit the first game's.
- [ ] Open the bundled second page and return to first; local media works.
- [ ] Rotate device, hide controls, restore controls, exit and reload.
- [ ] Import a single file from Files; try opening an HTML attachment from
  Claude. If app not offered from share sheet, save to Files and import there.
- [ ] Delete a game, reimport it, verify fresh state.
- [ ] Open the native console; copy logs. Check no permission prompts appear for
  camera, microphone, location or local network.

## Phase B — online device but browsing limited

- [ ] Use a known online connection; verify connectivity in an already allowed
  communications/download app. For the test, exhaust Safari's 15-minute
  Screen Time allocation and verify its restriction screen.
- [ ] In Pocket Game Lab menu, install and open parent network diagnostic; check both
  test-condition boxes, run automatic probes, then conduct every manual test.
- [ ] No Fetch/XHR, image, CSS, iframe, same-window, new-window, or script
  navigation to public example sites succeeds. No Safari or other browser opens
  in a way that grants access beyond its own allowance.
- [ ] Open extended security diagnostic; run fixed probes. No successful
  remote HTTP, WebSocket handshake, script preloading or STUN response; API
  exposure/inconclusive outcomes require investigation, not a pass.
- [ ] Verify that the original diagnostic's console logs include expected
  blocked attempts and that no external content renders.
- [ ] Try launch/exit/reload and suspend/resume. Re-run.
- [ ] Repeat with cellular data only and with Wi-Fi only, since enforcement
  must be independent of the active device network.

## Phase C — independent traffic verification (required)

A failed request in a web page can still emit packets, transmit a beacon, or
resolve a DNS name before failing. For security testing, observe real traffic.
Use a parent-controlled test network, not other users' traffic.

- [ ] Use UniFi gateway/client telemetry or a controlled network with packet
  capture to observe the test device; isolate it from other devices, close
  background apps and establish a baseline with Pocket Game Lab closed. Client
  traffic summaries alone may miss DNS, IPv6, UDP or LAN traffic.
- [ ] Ideally use a parent-controlled Mac on the test LAN to capture relevant
  traffic or run a test endpoint; inspect the endpoint logs and both IPv4 and
  IPv6 traffic. A dedicated LAN probe can be generated for that endpoint once
  its exact authorized address is known. This package deliberately does not
  scan LAN devices or include a general URL-entry tool.
- [ ] Verify *zero* attributable outbound traffic initiated by imported game
  code outside an authorized Nearby Play session, including DNS, TCP, UDP, HTTP/HTTPS,
  WebSocket, WebRTC/STUN, prefetch, and beacon tests. Record other system
  background traffic separately; it is not automatically evidence of leakage.
- [ ] Verify the deny proxy listens only on loopback and creates no outbound
  connections. Verify the Local Network prompt appears only after starting
  native Nearby Play hosting or joining.
- [ ] For failure-mode testing in a **development build only**, deliberately
  break the content rule list or proxy initialization and verify that no
  imported document can load. Revert the test changes and rebuild.
- [ ] Independent review of architecture and iOS SDK behavior, particularly
  non-HTTP networking, before treating Pocket Game Lab as unrestricted for local games.

## Phase D — Nearby Play preview

- [ ] Import the adapted Melon Rally on two iPhones. On a test Wi-Fi network
  without internet access, host from one phone and join from the other using
  the native Nearby Play list. Compare the verification numbers and confirm on
  both phones. Confirm both players can control their cars
  and see the same score. Check bot play without pairing.
- [ ] Observe Bonjour traffic and the authenticated peer connection from an
  independent capture point with visibility of LAN traffic. Confirm gameplay
  traffic reaches only the paired phone. Record Wi-Fi, IPv4 and IPv6 behavior.
- [ ] Cancel verification on either phone, approve on only one phone, try a
  second guest, and deny the Local Network prompt. Verify that unapproved peers
  do not receive gameplay messages.
- [ ] While waiting for a guest, background the host. Return within two minutes
  and verify the same host label reappears in discovery. Confirm that an
  expired host must start hosting again.
- [ ] Disconnect, reload, leave the game and background the app in separate
  runs. Verify the peer loses the session and traffic stops in each case.

## Report

| Field | Record |
|---|---|
| Build number / Git revision | |
| Device / OS | |
| Active network (Wi-Fi/cellular) | |
| Safari limit confirmed exhausted? | |
| XCTest result | |
| Primary diagnostic report | |
| Extended diagnostic report | |
| Local compatibility / state isolation | |
| Traffic capture / endpoint logs | |
| Known gaps | |

If any external access is demonstrated or egress cannot be ruled out, do not
grant unlimited access to this prototype. Remediate or investigate
OS-level filtering, then repeat the acceptance process. A no-access result
from the bundled diagnostic alone is not an airtight proof.
