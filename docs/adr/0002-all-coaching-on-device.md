# All coaching runs on the phone

Status: accepted, November 2026 (PR #76, closes #70).

Capture, detection, swing positions and coaching all run on the iPhone; the app makes no network call to coach a swing. The server pipeline was retired after its output proved unusable at the range (thin overlays, low-resolution upload, long hedged notes) while on-device measurement could draw and judge down-the-line swings directly.

A backend for accounts, payments or other API calls is expected later. That is a separate decision; moving swing measurement off the phone again needs a new ADR.
