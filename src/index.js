// HiFi Library: a provider for HiFi Player (SpotiFLAC-based) that serves music
// from the user's own hifi-api Worker. Search results can carry short-lived,
// signed CDN URLs so the app's play button streams the full track.

var SERVER = "https://hifi-api.atharvashirke.workers.dev";
var SESSION_KEY = "hifi_session";
var LIBRARY_TTL_MS = 10 * 60 * 1000;
var MAX_RESULTS = 24;

var cfg = {};
var library = null; // { loadedAt, tracks, albumTitles }

function json(text) {
  try {
    return JSON.parse(text);
  } catch (_) {
    return null;
  }
}

function errorText(response) {
  var body = response && json(response.body);
  if (body && body.error) return body.error;
  return "HTTP " + (response ? response.statusCode : "error");
}

// Response headers may be a map of strings or of string arrays.
function headerValues(headers, name) {
  if (!headers) return [];
  var out = [];
  for (var key in headers) {
    if (key.toLowerCase() !== name) continue;
    var value = headers[key];
    if (Array.isArray(value)) out = out.concat(value);
    else if (value != null) out.push(String(value));
  }
  return out;
}

function sessionCookie() {
  return credentials.get(SESSION_KEY) || "";
}

function login() {
  var user = String(cfg.username || "").trim();
  var pass = String(cfg.password || "");
  if (!user || !pass) {
    return { success: false, error: "Enter your username and password first" };
  }
  var response = http.post(
    SERVER + "/api/auth/login",
    JSON.stringify({ username: user, password: pass }),
    {
      "Content-Type": "application/json",
      Accept: "application/json",
      // hifi-api rejects state-changing requests from other origins (CSRF).
      Origin: SERVER,
    }
  );
  if (!response || response.error) {
    return { success: false, error: (response && response.error) || "Network error" };
  }
  if (response.statusCode !== 200) {
    return { success: false, error: errorText(response) };
  }
  var token = "";
  var cookies = headerValues(response.headers, "set-cookie");
  for (var i = 0; i < cookies.length && !token; i++) {
    var match = /hifi_session=([^;,\s]+)/.exec(cookies[i]);
    if (match) token = match[1];
  }
  if (!token) return { success: false, error: "Server did not return a session" };
  credentials.store(SESSION_KEY, "hifi_session=" + token);
  library = null;
  var info = json(response.body);
  var name = info && info.user ? info.user.displayName || info.user.username : user;
  return { success: true, message: "Signed in as " + name };
}

// Signs in again (once) when there is no session or it expired.
function authed(method, path, body) {
  for (var attempt = 0; attempt < 2; attempt++) {
    var cookie = sessionCookie();
    if (!cookie) {
      var result = login();
      if (!result.success) throw new Error(result.error);
      cookie = sessionCookie();
    }
    var headers = { Accept: "application/json", Cookie: cookie };
    var response;
    if (method === "GET") {
      response = http.get(SERVER + path, headers);
    } else {
      headers["Content-Type"] = "application/json";
      headers.Origin = SERVER;
      response = http.post(SERVER + path, JSON.stringify(body), headers);
    }
    if (!response || response.error) {
      throw new Error((response && response.error) || "Network error");
    }
    if (response.statusCode === 401 && attempt === 0) {
      credentials.remove(SESSION_KEY);
      continue;
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw new Error(errorText(response));
    }
    return json(response.body);
  }
  throw new Error("Sign-in failed");
}

function loadLibrary() {
  if (library && Date.now() - library.loadedAt < LIBRARY_TTL_MS) return library;
  var data = authed("GET", "/api/library");
  if (!data || !Array.isArray(data.tracks)) throw new Error("Unexpected library response");
  var albumTitles = {};
  var albums = data.albums || [];
  for (var i = 0; i < albums.length; i++) albumTitles[albums[i].id] = albums[i].title || "";
  library = { loadedAt: Date.now(), tracks: data.tracks, albumTitles: albumTitles };
  return library;
}

var EXTENSIONS = { flac: ".flac", alac: ".m4a", aac: ".m4a", opus: ".opus", mp3: ".mp3", vorbis: ".ogg", wav: ".wav", pcm: ".wav" };

function extensionFor(track) {
  return EXTENSIONS[String((track && track.codec) || "").toLowerCase()] || ".flac";
}

function toResult(track, lib) {
  var quality = track.lossless
    ? (track.bitDepth || 16) + "-bit/" + Math.round((track.sampleRate || 44100) / 100) / 10 + "kHz " + (track.codec || "")
    : (track.codec || "") + (track.bitrate ? " " + Math.round(track.bitrate / 1000) + "kbps" : "");
  return {
    id: track.id,
    name: track.title || "",
    artists: track.artistLine || "",
    album_name: lib.albumTitles[track.albumId] || "",
    album_id: track.albumId || "",
    duration_ms: Math.round((track.duration || 0) * 1000),
    cover_url: track.cover ? SERVER + "/covers/" + track.cover + "-512.webp" : "",
    release_date: track.year ? String(track.year) : "",
    audio_quality: quality.trim(),
  };
}

function findTrack(id) {
  var tracks = loadLibrary().tracks;
  for (var i = 0; i < tracks.length; i++) if (tracks[i].id === id) return tracks[i];
  return null;
}

function normalize(text) {
  return String(text || "").toLowerCase();
}

function search(query) {
  var lib = loadLibrary();
  var words = normalize(query).split(/\s+/).filter(Boolean);
  if (!words.length) return [];
  var scored = [];
  for (var i = 0; i < lib.tracks.length; i++) {
    var t = lib.tracks[i];
    var title = normalize(t.title);
    var hay = title + " " + normalize(t.artistLine) + " " + normalize(lib.albumTitles[t.albumId]);
    var all = true;
    for (var w = 0; w < words.length && all; w++) all = hay.indexOf(words[w]) >= 0;
    if (!all) continue;
    var q = words.join(" ");
    var score = title === q ? 0 : title.indexOf(q) === 0 ? 1 : title.indexOf(q) >= 0 ? 2 : 3;
    scored.push({ score: score, track: t });
  }
  scored.sort(function (a, b) {
    return a.score - b.score || normalize(a.track.title).localeCompare(normalize(b.track.title));
  });
  return scored.slice(0, MAX_RESULTS).map(function (s) {
    return s.track;
  });
}

// Signed, self-authenticating CDN URLs (valid for about an hour), 8 per request.
function signedUrls(ids) {
  var urls = {};
  for (var i = 0; i < ids.length; i += 8) {
    var data = authed("POST", "/api/stream-urls", { ids: ids.slice(i, i + 8) });
    var batch = (data && data.urls) || {};
    for (var id in batch) if (batch[id] && batch[id].url) urls[id] = batch[id].url;
  }
  return urls;
}

// The app's existing PreviewButton plays preview_url as a network source. Use
// full-track signed URLs here so provider-search results can stream without a
// separate download or an unsupported manifest provider type.
function attachStreamUrls(results, tracks) {
  if (!tracks.length) return results;
  var urls = signedUrls(tracks.map(function (track) {
    return track.id;
  }));
  for (var i = 0; i < results.length; i++) {
    if (urls[results[i].id]) results[i].preview_url = urls[results[i].id];
  }
  return results;
}

registerExtension({
  initialize: function (settings) {
    cfg = settings || {};
  },

  cleanup: function () {
    library = null;
  },

  login: function () {
    try {
      return login();
    } catch (e) {
      return { success: false, error: String((e && e.message) || e) };
    }
  },

  customSearch: function (query) {
    var lib = loadLibrary();
    var tracks = search(query);
    var results = tracks.map(function (t) {
      return toResult(t, lib);
    });
    try {
      return attachStreamUrls(results, tracks);
    } catch (e) {
      log.warn("HiFi Library: could not sign stream URLs: " + e);
      return results;
    }
  },

  searchTracks: function (query, limit) {
    var lib = loadLibrary();
    var tracks = search(query).slice(0, limit || MAX_RESULTS);
    var results = tracks.map(function (t) {
      return toResult(t, lib);
    });
    try {
      attachStreamUrls(results, tracks);
    } catch (e) {
      log.warn("HiFi Library: could not sign stream URLs: " + e);
    }
    return {
      tracks: results,
      total: tracks.length,
    };
  },

  getTrack: function (id) {
    var t = findTrack(id);
    if (!t) return null;
    var result = toResult(t, loadLibrary());
    try {
      attachStreamUrls([result], [t]);
    } catch (e) {
      log.warn("HiFi Library: could not sign stream URL: " + e);
    }
    return result;
  },

  checkAvailability: function (isrc, trackName, artistName, opts) {
    var wanted = opts && opts.track && opts.track.id;
    if (wanted && findTrack(wanted)) {
      return { available: true, track_id: wanted, skip_fallback: true };
    }
    var name = normalize(trackName);
    var artist = normalize(artistName);
    var tracks = loadLibrary().tracks;
    for (var i = 0; i < tracks.length; i++) {
      var t = tracks[i];
      if (normalize(t.title) === name && (!artist || normalize(t.artistLine).indexOf(artist) >= 0)) {
        return { available: true, track_id: t.id, skip_fallback: true };
      }
    }
    return { available: false };
  },

  download: function (trackId, quality, outputPath, onProgress) {
    try {
      var track = findTrack(trackId);
      if (!track) return { success: false, error_message: "Track is not in your library", error_type: "not_found" };
      var url = signedUrls([trackId])[trackId];
      if (!url) return { success: false, error_message: "This track's file is not uploaded yet", error_type: "not_found" };
      if (onProgress) onProgress(1);
      var result = file.download(url, outputPath, { chunked: true, resume: true, maxAttempts: 3 });
      if (!result || result.success === false || result.error) {
        return { success: false, error_message: (result && result.error) || "Download failed" };
      }
      if (onProgress) onProgress(100);
      return { success: true, file_path: outputPath, actual_extension: extensionFor(track) };
    } catch (e) {
      return { success: false, error_message: String((e && e.message) || e) };
    }
  },
});
