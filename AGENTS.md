# GameBox project guidance

This is a security-first local HTML game runtime for iOS, not a browser.
Read README.md and Docs/THREAT-MODEL.md before changes.

- Use public Apple APIs only; no new package dependencies without approval.
- Do not relax network controls, URL scheme restrictions, CSP, filesystem
  containment, or per-game storage isolation to fix compatibility.
- Treat all imported HTML/JS and log messages as untrusted.
- Preserve fail-closed preflight before serving imported content.
- Avoid arbitrary native JavaScript bridges or opening URLs from game code.
- Add focused tests for security changes. Run Xcode tests on simulator/device
  when Xcode is available; run Tests/validate_source.py for static checks.
- Clearly distinguish static checks, simulator tests, actual device tests
  and independently observed network behavior. Never claim airtight isolation
  from a failed network request or from JavaScript API removal.
- Keep the app minimal while validating network isolation. ZIP import,
  dedicated share extension, and OS-level firewall are future work.
