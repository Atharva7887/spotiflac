# Online playback integration plan

This feature adds **online playback for music in the user's own FreeSpoti library** to the SpotiFLAC app. It does not retrieve audio from third-party streaming services or use shared/borrowed credentials. SpotiFLAC's existing Flutter/Rust/native playback stack stays in place.

## User experience

- Add a **FreeSpoti Library** destination in Settings, with server URL, username, and password fields.
- Login against the configured FreeSpoti Cloudflare Worker. Keep the session cookie in secure storage; do not put passwords, cookies, or bearer tokens in app settings, queue metadata, logs, or analytics.
- Browse and search the authenticated remote library. Show track, artist, album, cover, duration, and available quality.
- Show a **Play online** action for each remote track. It streams the user's own uploaded audio from Hugging Face through the existing `/api/stream/:id` signed redirect.
- Keep **Download** as a separate optional action, and only for a user-authorized source. Online play must not enqueue or save an audio file.
- Support logout and clear remote cached metadata when the account changes or logs out.

## Architecture

```text
Flutter FreeSpoti Library UI (Android + web)
    │ HTTPS; session cookie only to configured Worker origin
    ▼
FreeSpoti Cloudflare Worker / Hono API
    ├─ POST /api/auth/login → HttpOnly hifi_session cookie
    ├─ GET  /api/library → metadata and track ids
    └─ GET  /api/stream/:id → 302 short-lived signed Hugging Face URL
                                      │
                                      └── audio bytes stream directly from HF

RemoteTrack → PlayableMedia(source = authenticated worker /api/stream/id)
            → existing MusicPlayerHandler / PlaybackDeck URL source
            → Android, iOS, desktop internal player
```

The Worker URL is the only origin receiving the app's session cookie. The redirect to Hugging Face must not forward that cookie. Range requests/seeking should continue to use normal HTTP playback. The online stream should bypass local-file USB/direct-bit-perfect processing, AutoMix analysis, and ReplayGain file probing unless a stream explicitly provides safe metadata.

## Delivery phases

1. Add remote-account configuration and secure session persistence without changing existing local-library settings.
2. Implement typed auth/library API client with origin-scoped cookie handling and tests for login, logout, expiration, and server URL validation.
3. Add a remote-library screen with search, metadata, quality labels, and Play online; do not materialize remote tracks as local files.
4. Construct `PlayableMedia` entries and queue them through the existing player with the authenticated stream endpoint as the URL source. Verify seek/range support, lock-screen metadata, background playback, and queue navigation on Android and supported platforms.
5. Add optional local download only as an explicit action, using the existing download destination and queue after checking the account/source authorization contract.
6. Add tests for playback routing, no-download online play, credential isolation on redirects, logout cleanup, and failure/empty states.

## API contract assumptions to confirm during implementation

- Login is `POST /api/auth/login` with `{username, password}` and sets `hifi_session`.
- Library is `GET /api/library`, returning `tracks`, `albums`, and `artists`; track rows include `id`, `title`, `artistLine`, `duration`, `codec`, `lossless`, `bitDepth`, `sampleRate`, `cover`.
- Streaming is `GET /api/stream/:trackId`, redirecting to a short-lived signed CDN URL.
- The current service uses browser same-origin cookies. For native Flutter clients, CORS/origin and cookie behavior must be intentionally supported by the Worker; do not weaken CSRF protections globally to accommodate the app.

## Safety and privacy constraints

- Only stream tracks belonging to the signed-in user's configured library.
- Do not fetch full-length audio from Spotify, Deezer, YouTube, Tidal, Qobuz, or Amazon APIs.
- Do not implement relay endpoints, service-token sharing, or mechanisms that bypass subscriptions/access controls.
- Validate `https` server origins in production and bind cookies to that origin only.
- Never send session credentials to a CDN redirect target; follow redirects without credentials and clear secrets on logout.
