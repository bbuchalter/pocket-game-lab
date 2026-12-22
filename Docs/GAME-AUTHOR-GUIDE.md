# Pocket Game Lab Game Author Guide

Pocket Game Lab runs local HTML games on iPhone and iPad. This guide describes the 0.1 runtime for game authors and coding agents.

## Package and import your game

- For a self-contained game, save a single UTF-8 `.html` file with inline CSS and JavaScript.
- For a multi-file game, put `index.html` or `index.htm` at the root of a folder. Bundle scripts, styles, images, fonts, sounds, and data in that folder. Use relative paths such as `./assets/ball.png` and import the whole folder from Files.
- Bundle browser-ready third-party libraries and their license notices. Choose versions that work without remote services, workers, or `eval()`.
- Keep each file within 64 MiB and the project within 256 MiB and 4,096 entries. Hidden files are skipped. ZIP archives require extraction before import.
- Pocket Game Lab copies games during import. Reimport after changing the source files in Files.

## Runtime capabilities

| Capability | Author guidance |
| --- | --- |
| HTML, CSS, JavaScript, and Canvas | Use these for the core game. Provide touch controls and adapt the layout to the available screen size. |
| Local assets and pages | Use relative URLs within the imported folder. Open additional HTML pages in the same view. |
| Audio and WebGL | Start audio from a user gesture. Detect WebGL support and provide a fallback if it is needed for gameplay. |
| Local data and saves | The bundled demo exercises relative JSON `fetch()` and `localStorage`. Test both in the app, handle errors, and verify that saves survive reopening. Test ES modules on the target iOS version if you use them. |
| Network and multiplayer | Design for offline play. Remote assets and browser networking APIs are outside the supported runtime. The development build includes an experimental native Nearby Play interface. Keep a solo or same-device mode available. |
| Other browser APIs | Avoid workers, iframes, popups, external navigation, camera, microphone, geolocation, motion sensors, and `eval()` or `new Function()`. |

## Verify in Pocket Game Lab

Import the game on the target iPhone or iPad. Try every mode, verify touch controls and audio after tapping, and reopen the game to check saves. Test with the device offline to catch accidental dependencies on remote assets. The app’s console can help diagnose failed loads and script errors. The bundled Orbit Tap demo provides a working source example of local assets, touch controls, and optional capability checks.

## Nearby Play preview

Feature-detect `window.pocketGameLabNearby?.version === 1`. This reports interface availability. Import the same game on both devices and connect them to the same Wi-Fi network. In the native **Nearby Play** toolbar panel, host on one device and select its label from **Find nearby games** on the other. Compare the verification number shown on both screens and confirm on both devices. The game receives the connection event after both players approve.

Hosting pauses while Pocket Game Lab is in the background and resumes with the same host label if the host returns within the original two-minute window. Backgrounding during verification or gameplay ends that connection.

| JavaScript interface | Behavior |
| --- | --- |
| `pocketGameLabNearby.send(text)` | Queues a best-effort UTF-8 string of up to 4,096 bytes for the current peer. Returns no delivery receipt. The runtime drops messages during disconnect, under backpressure, or when rate-limited. Send periodic snapshots or add acknowledgements for important game actions. |
| `pglnearbyconnection` on `window` | `event.detail` is `"host"` or `"join"` when the paired session opens, and `null` when it closes. Register a listener when the document loads. Reload, navigation, backgrounding, and leaving the game end the session. |
| `pglnearbymessage` on `window` | `event.detail` is the peer’s string payload. Treat it as untrusted. For JSON, catch parse errors, validate the schema and bounds, and display strings as text. |

```js
const nearby = window.pocketGameLabNearby;
if (nearby?.version === 1) {
  window.addEventListener('pglnearbyconnection', ({ detail: role }) => {
    if (role) nearby.send(JSON.stringify({ type: 'ready', role }));
  });
  window.addEventListener('pglnearbymessage', ({ detail }) => {
    console.log('Received a peer message of length', detail.length);
  });
}
```

The [adapted Melon Rally example](../Examples/melon-rally-nearby.html) uses host-authoritative snapshots and guest input messages. Its bot and same-device modes work independently of pairing. This preview requires two-device and independent network verification before release.

## Prompt for a coding agent

> Build an offline HTML game for Pocket Game Lab 0.1 using this guide. Deliver either a self-contained HTML file or a folder with a root `index.html` and all dependencies bundled. Use relative asset paths and touch controls. Make the game playable without network access, WebRTC, or persistent storage.
