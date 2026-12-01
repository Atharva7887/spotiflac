// Runs src/index.js against a fake hifi-api with the host globals SpotiFLAC provides.
// Usage: node test/run.js
const fs = require("fs");
const path = require("path");
const assert = require("assert");
const vm = require("vm");

const SERVER = "https://hifi-api.atharvashirke.workers.dev";
const library = {
  version: "3",
  artists: [],
  albums: [{ id: "al1", title: "Random Access Memories" }],
  tracks: [
    { id: "t1", title: "Get Lucky", albumId: "al1", artistLine: "Daft Punk, Pharrell Williams", duration: 369.6, codec: "FLAC", lossless: true, bitDepth: 24, sampleRate: 88200, cover: "c1", year: 2013 },
    { id: "t2", title: "Instant Crush", albumId: "al1", artistLine: "Daft Punk, Julian Casablancas", duration: 337.5, codec: "AAC", lossless: false, bitrate: 256000, cover: null },
  ],
};

const calls = [];
const store = {};
let sessionValid = true;
const http = {
  post(url, body, headers) {
    calls.push({ method: "POST", url, headers });
    assert.strictEqual(headers.Origin, SERVER, "POST must carry Origin");
    if (url.endsWith("/api/auth/login")) {
      const b = JSON.parse(body);
      if (b.password !== "secret") return { statusCode: 401, body: JSON.stringify({ error: "Wrong username or password" }), headers: {} };
      return {
        statusCode: 200,
        body: JSON.stringify({ user: { username: "atharva", displayName: "Atharva" } }),
        headers: { "Set-Cookie": ["other=1; Path=/", "hifi_session=tok123; HttpOnly; Path=/; Max-Age=2592000"] },
      };
    }
    if (url.endsWith("/api/stream-urls")) {
      assert.strictEqual(headers.Cookie, "hifi_session=tok123");
      const ids = JSON.parse(body).ids;
      assert.ok(ids.length <= 8);
      const urls = {};
      for (const id of ids) urls[id] = { url: `https://cas-bridge.xethub.hf.co/${id}?Expires=1`, expiresAt: 1 };
      return { statusCode: 200, body: JSON.stringify({ urls }), headers: {} };
    }
    return { statusCode: 404, body: "{}", headers: {} };
  },
  get(url, headers) {
    calls.push({ method: "GET", url, headers });
    if (!sessionValid) {
      sessionValid = true;
      return { statusCode: 401, body: JSON.stringify({ error: "Session expired" }), headers: {} };
    }
    assert.strictEqual(headers.Cookie, "hifi_session=tok123");
    if (url.endsWith("/api/library")) return { statusCode: 200, body: JSON.stringify(library), headers: {} };
    return { statusCode: 404, body: "{}", headers: {} };
  },
};

let ext = null;
// Objects made inside the vm sandbox have its own prototypes; compare their JSON.
const plain = (v) => JSON.parse(JSON.stringify(v));
const downloads = [];
const sandbox = {
  console,
  http,
  credentials: {
    store: (k, v) => (store[k] = v),
    get: (k) => store[k],
    has: (k) => k in store,
    remove: (k) => delete store[k],
  },
  file: { download: (url, out) => (downloads.push({ url, out }), { success: true }) },
  log: { warn: () => {}, info: () => {}, debug: () => {}, error: () => {} },
  registerExtension: (e) => (ext = e),
};
vm.createContext(sandbox);
vm.runInContext(fs.readFileSync(path.join(__dirname, "../src/index.js"), "utf8"), sandbox);
assert.ok(ext, "registerExtension was called");

// Wrong password is reported, not thrown.
ext.initialize({ username: "atharva", password: "nope" });
assert.deepStrictEqual(plain(ext.login()), { success: false, error: "Wrong username or password" });

ext.initialize({ username: "atharva", password: "secret" });
const login = ext.login();
assert.strictEqual(login.success, true, JSON.stringify(login));
assert.strictEqual(store.hifi_session, "hifi_session=tok123");

const results = ext.customSearch("daft lucky");
assert.strictEqual(results.length, 1);
const r = results[0];
assert.strictEqual(r.id, "t1");
assert.strictEqual(r.name, "Get Lucky");
assert.strictEqual(r.artists, "Daft Punk, Pharrell Williams");
assert.strictEqual(r.album_name, "Random Access Memories");
assert.strictEqual(r.duration_ms, 369600);
assert.strictEqual(r.cover_url, SERVER + "/covers/c1-512.webp");
assert.strictEqual(r.preview_url, "https://cas-bridge.xethub.hf.co/t1?Expires=1");
assert.strictEqual(r.audio_quality, "24-bit/88.2kHz FLAC");

assert.strictEqual(ext.customSearch("daft").length, 2);
assert.strictEqual(ext.customSearch("nothing here").length, 0);

// All search APIs that feed the app's play button return signed full-track URLs.
const providerSearch = ext.searchTracks("instant", 5);
assert.strictEqual(providerSearch.tracks[0].id, "t2");
assert.strictEqual(providerSearch.tracks[0].preview_url, "https://cas-bridge.xethub.hf.co/t2?Expires=1");
const fetchedTrack = ext.getTrack("t1");
assert.strictEqual(fetchedTrack.preview_url, "https://cas-bridge.xethub.hf.co/t1?Expires=1");
assert.strictEqual(ext.getTrack("missing"), null);

const avail = ext.checkAvailability("", "Instant Crush", "Daft Punk", {});
assert.deepStrictEqual(plain(avail), { available: true, track_id: "t2", skip_fallback: true });

const dl = ext.download("t2", "", "/tmp/out", () => {});
assert.strictEqual(dl.success, true);
assert.strictEqual(dl.actual_extension, ".m4a");
assert.strictEqual(downloads[0].url, "https://cas-bridge.xethub.hf.co/t2?Expires=1");

// An expired session signs in again once and retries.
ext.cleanup();
sessionValid = false;
assert.strictEqual(ext.searchTracks("instant", 5).tracks[0].id, "t2");

console.log("all extension checks passed");
