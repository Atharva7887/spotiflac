# HiFi Library extension

A HiFi Player (SpotiFLAC-based) extension that searches, streams and saves
music from your own library on the hifi-api Worker.

## Install

In HiFi Player, open **Repo**, tap **Add Repository** and enter:

```
https://raw.githubusercontent.com/Atharva7887/spotiflac/hifi-library/registry.json
```

Install **HiFi Library**, open its settings, enter your hifi-api username and
password, then tap **Sign in**.

## How it works

- Sign-in: `POST /api/auth/login`; the `hifi_session` cookie is kept in the
  extension's encrypted credential store, never in settings or logs.
- Search: `GET /api/library`, cached for 10 minutes and searched on the phone.
- Streaming: `POST /api/stream-urls` gives short-lived signed CDN URLs. Track
  results expose these through `preview_url`, which the app's play button uses
  to stream the full song without saving it. The extension adds stream URLs to
  custom search, provider search, and individual track results.
- Download: the same signed URL is saved to the app's download folder.

## Release a new version

1. Edit `src/`, bump `version` in `src/manifest.json`, run `node test/run.js`.
2. Zip `src/manifest.json` and `src/index.js` (at the zip root) as
   `hifi-library.spotiflac-ext`.
3. Update `version` and `sha256` in `registry.json`, commit and push this
   `hifi-library` branch. This branch's registry lists only HiFi Library.
