/* ============================================================================
 * HeyGen LiveAvatar companion module for THE ROOM
 * ----------------------------------------------------------------------------
 * Standalone companion to ~/workspace/rich_gang_ai/site/room.html.
 * Lives OUTSIDE #root on purpose: room.html is a compiled React 18.3.1 bundle
 * and this module never touches the React tree, the bundle, or #root.
 *
 * What it does:
 *   1. POSTs {seat} to the minter service's /api/launch-form (minter URL is
 *      typed in by the user in the panel; default empty; never prefilled).
 *   2. Joins the LiveKit room the minter returns (livekit_url +
 *      livekit_client_token) and attaches the avatar's remote video track
 *      to #heygenVideo (audio track to #heygenAudio).
 *   3. Keeps the session alive with POST /api/keep-alive every 2 minutes
 *      while live; POSTs /api/session-stop on STOP / disconnect / unload.
 *
 * Security rules (hard):
 *   - The browser NEVER sees a HeyGen/LiveAvatar API key or a LiveAvatar
 *     session token. The minter (backend) owns those; the browser only ever
 *     receives a short-lived LiveKit client token from the minter.
 *   - No key, token, or secret is written into the DOM, localStorage, or
 *     logs. Only a truncated session id (first 8 chars) is ever displayed.
 *   - Nothing auto-starts on page load. Sessions cost credits (FULL mode:
 *     2 credits/min), so a session starts only when the user presses START.
 *   - On ANY failure the video is hidden, the failure reason is shown in
 *     plain words in the status line, and the Room is otherwise untouched.
 *
 * No double-speak: room.html has no speechSynthesis / TTS of its own, so
 * there is no TTS conflict. Speaking is via the LiveKit data channel
 * (topic "agent-control", avatar.speak_text) — see RoomHeyGen.speakText(),
 * which is exposed for the Room to call later; it is NOT wired to any UI
 * here and is untested against a live session.
 *
 * LiveKit client library: livekit-client 2.26.3, UMD build, loaded LAZILY
 * (only when START is pressed, so the Room loads exactly as before until
 * the user opts in):
 *   https://cdn.jsdelivr.net/npm/livekit-client@2.26.3/dist/livekit-client.umd.min.js
 * Verified 2026-12-12: jsDelivr data API lists 2.26.3 as the npm "latest"
 * tag and lists /dist/livekit-client.umd.min.js as the package default
 * entrypoint; the official LiveKit client-sdk-js README documents the same
 * UMD path with the `LivekitClient` global.
 *
 * Minter contract (coded against, UNVERIFIED — ~/workspace/liveavatar-minter/
 * did not exist when this was written, 2026-12-12):
 *   POST {MINTER_BASE}/api/launch-form {seat}
 *     -> {session_id, livekit_url, livekit_client_token,
 *         max_session_duration, ws_url, avatar:{id,name}, seat}
 *   POST {MINTER_BASE}/api/keep-alive {session_id}
 *   POST {MINTER_BASE}/api/session-stop {session_id, reason}
 * Seats map to avatars server-side. If the minter has no avatar for a seat
 * it falls back to its default avatar; this panel shows whichever avatar
 * the minter reports in its reply, plainly, and says so when the minter
 * reports no avatar details.
 *
 * Proper in-tab integration (AVATARS / VOICE tab inside the React source)
 * is a documented next step for when the React source is available — this
 * floating panel is the standalone companion, not that integration.
 * ========================================================================== */
(function () {
  'use strict';

  /* ---- Config ---------------------------------------------------------- */
  var LIVEKIT_UMD_URL =
    'https://cdn.jsdelivr.net/npm/livekit-client@2.26.3/dist/livekit-client.umd.min.js';
  var KEEP_ALIVE_MS = 120000; // 2 minutes, per minter contract
  var LAUNCH_TIMEOUT_MS = 15000;
  var LIB_LOAD_TIMEOUT_MS = 20000;
  var MAX_KEEP_ALIVE_FAILURES = 2;

  /* ---- Element handles (all outside #root) ------------------------------ */
  function el(id) { return document.getElementById(id); }
  var videoEl, audioEl, minterInput, seatSelect, startBtn, stopBtn,
      statusEl, avatarLineEl, panelEl, toggleBtn;

  /* ---- State (in-memory only; nothing persisted, nothing secret) -------- */
  var room = null;
  var sessionId = null;
  var minterBase = '';
  var currentSeat = '';
  var keepAliveTimer = null;
  var keepAliveFailures = 0;
  var isLive = false;
  var isStarting = false;
  var stopping = false;

  /* ---- UI helpers -------------------------------------------------------- */
  function setStatus(text, kind) {
    if (!statusEl) return;
    statusEl.textContent = text;
    statusEl.setAttribute('data-kind', kind || 'info');
  }

  function setAvatarLine(text) {
    if (avatarLineEl) avatarLineEl.textContent = text;
  }

  function showVideo(show) {
    if (!videoEl) return;
    videoEl.hidden = !show;
    if (!show) {
      try { videoEl.srcObject = null; } catch (e) { /* already detached */ }
      videoEl.removeAttribute('src');
      // No videoEl.load() here: detaching + removing src is enough, and
      // load() is a no-op/noise in non-browser DOMs.
    }
  }

  function setButtons() {
    if (startBtn) startBtn.disabled = isLive || isStarting;
    if (stopBtn) stopBtn.disabled = !isLive && !isStarting;
  }

  function shortId(id) {
    if (!id) return '(unknown)';
    return String(id).slice(0, 8) + '…';
  }

  function normalizeBase(raw) {
    var b = (raw || '').trim().replace(/\/+$/, '');
    if (!b) return '';
    if (!/^https?:\/\//i.test(b)) return null; // invalid scheme
    return b;
  }

  /* ---- Minter calls (no credentials ever sent or stored here) ------------ */
  function postJson(path, body, timeoutMs) {
    var ms = timeoutMs || LAUNCH_TIMEOUT_MS;
    // Timeout via Promise.race (not AbortController): AbortSignal objects
    // are realm-specific, and a signal from another realm makes fetch
    // reject with a confusing type error instead of timing out.
    var timeoutErr = new Error('Timed out after ' + (ms / 1000) + 's');
    timeoutErr.name = 'HeyGenTimeout';
    var timeout = new Promise(function (_, reject) {
      setTimeout(function () { reject(timeoutErr); }, ms);
    });
    var attempt = fetch(minterBase + path, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(body || {}),
    });
    return Promise.race([attempt, timeout]);
  }

  function bestEffortSessionStop(reason) {
    if (!sessionId || !minterBase) return Promise.resolve();
    var sid = sessionId;
    var base = minterBase;
    try {
      return fetch(base + '/api/session-stop', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ session_id: sid, reason: reason || 'user-stop' }),
        keepalive: true,
      }).catch(function () { /* best effort only; never surface */ });
    } catch (e) {
      return Promise.resolve();
    }
  }

  /* ---- LiveKit library: lazy load, only on START ------------------------- */
  var livekitPromise = null;
  function loadLiveKit() {
    if (window.LivekitClient) return Promise.resolve(window.LivekitClient);
    if (livekitPromise) return livekitPromise;
    livekitPromise = new Promise(function (resolve, reject) {
      var s = document.createElement('script');
      var done = false;
      var timer = setTimeout(function () {
        if (!done) { done = true; reject(new Error('Timed out loading the LiveKit client library.')); }
      }, LIB_LOAD_TIMEOUT_MS);
      s.onload = function () {
        if (done) return;
        done = true;
        clearTimeout(timer);
        if (window.LivekitClient) resolve(window.LivekitClient);
        else reject(new Error('LiveKit client library loaded but did not define window.LivekitClient.'));
      };
      s.onerror = function () {
        if (done) return;
        done = true;
        clearTimeout(timer);
        reject(new Error('Could not download the LiveKit client library from the CDN. Check network / CDN access.'));
      };
      s.src = LIVEKIT_UMD_URL;
      document.head.appendChild(s);
    });
    return livekitPromise;
  }

  /* ---- Track handling ------------------------------------------------------ */
  function attachRemoteTrack(track) {
    if (!track) return;
    var LK = window.LivekitClient;
    if (!LK) return;
    if (track.kind === LK.Track.Kind.Video) {
      track.attach(videoEl);
      showVideo(true);
    } else if (track.kind === LK.Track.Kind.Audio) {
      track.attach(audioEl);
    }
  }

  function attachExistingTracks() {
    if (!room) return;
    room.remoteParticipants.forEach(function (participant) {
      participant.trackPublications.forEach(function (pub) {
        if (pub.track) attachRemoteTrack(pub.track);
      });
    });
  }

  /* ---- Keep-alive ---------------------------------------------------------- */
  function startKeepAlive() {
    stopKeepAlive();
    keepAliveFailures = 0;
    keepAliveTimer = setInterval(function () {
      if (!isLive || !sessionId) return;
      postJson('/api/keep-alive', { session_id: sessionId })
        .then(function (res) {
          if (!res.ok) throw new Error('HTTP ' + res.status);
          keepAliveFailures = 0;
        })
        .catch(function (err) {
          keepAliveFailures += 1;
          if (keepAliveFailures >= MAX_KEEP_ALIVE_FAILURES) {
            setStatus('Keep-alive failed twice (' + (err && err.message ? err.message : 'network error') +
              ') — stopping the avatar session so it does not hang.', 'error');
            stop('keep-alive-failed');
          } else {
            setStatus('AVATAR LIVE — keep-alive failed once (' +
              (err && err.message ? err.message : 'network error') +
              '); will retry in 2 min. Avatar may stop if the minter cannot be reached.', 'warn');
          }
        });
    }, KEEP_ALIVE_MS);
  }

  function stopKeepAlive() {
    if (keepAliveTimer) { clearInterval(keepAliveTimer); keepAliveTimer = null; }
  }

  /* ---- START ---------------------------------------------------------------- */
  function start() {
    if (isLive || isStarting) return;
    var rawBase = minterInput ? minterInput.value : '';
    var base = normalizeBase(rawBase);
    if (base === '') {
      setStatus('Enter the minter URL first — nothing started. The minter service URL goes in the box above.', 'warn');
      if (minterInput) minterInput.focus();
      return;
    }
    if (base === null) {
      setStatus('That minter URL does not start with http:// or https:// — nothing started.', 'error');
      return;
    }
    minterBase = base;
    currentSeat = seatSelect ? seatSelect.value : '';
    isStarting = true;
    setButtons();
    setAvatarLine('No avatar assigned yet.');
    setStatus('Starting avatar session for ' + currentSeat + '…', 'info');

    postJson('/api/launch-form', { seat: currentSeat })
      .then(function (res) {
        if (!res.ok) {
          return res.text().then(function (t) {
            throw new Error('Minter replied with HTTP ' + res.status +
              (t ? ' — ' + t.slice(0, 200) : '') + '. No session started, no credits used.');
          });
        }
        return res.json();
      })
      .then(function (data) {
        if (!data || typeof data !== 'object') {
          throw new Error('Minter replied with something that is not JSON. No session started.');
        }
        if (!data.session_id || !data.livekit_url || !data.livekit_client_token) {
          throw new Error('Minter replied but did not return LiveKit room details ' +
            '(session_id / livekit_url / livekit_client_token). Session not started.');
        }
        sessionId = data.session_id;
        // Show plainly which avatar the minter actually assigned. If the
        // minter fell back to a default for this seat, that is what it
        // reports here — the panel never claims the seat's own avatar.
        if (data.avatar && (data.avatar.name || data.avatar.id)) {
          setAvatarLine('Avatar: ' + (data.avatar.name || data.avatar.id) +
            (data.avatar.id && data.avatar.name ? ' (' + data.avatar.id + ')' : '') +
            ' — assigned by the minter for seat "' + currentSeat + '".');
        } else {
          setAvatarLine('Avatar assigned by the minter (it did not report which one). Seat: "' + currentSeat + '".');
        }
        return loadLiveKit().then(function (LK) {
          return joinLiveKit(LK, data.livekit_url, data.livekit_client_token);
        }).catch(function (err) {
          // A LiveKit session was created on the minter; shut it down so
          // it does not keep costing credits.
          bestEffortSessionStop('livekit-load-failed');
          sessionId = null;
          throw err;
        });
      })
      .then(function () {
        isStarting = false;
        isLive = true;
        setButtons();
        setStatus('AVATAR LIVE — ' + currentSeat + ' (session ' + shortId(sessionId) +
          '). Video above is the live avatar. STOP ends the session.', 'live');
        startKeepAlive();
      })
      .catch(function (err) {
        isStarting = false;
        isLive = false;
        setButtons();
        showVideo(false);
        var msg = err && err.message ? err.message : String(err);
        if (err && err.name === 'HeyGenTimeout') {
          msg = 'Minter did not answer within ' + (LAUNCH_TIMEOUT_MS / 1000) +
            's at ' + minterBase + ' — is the minter service running? No session started, no credits used.';
        } else if (err && err.name === 'TypeError') {
          // fetch network failure (connection refused, DNS, offline, CORS).
          // Name check (not instanceof): the error may come from another
          // realm, where instanceof TypeError is false.
          // fetch network failure (connection refused, DNS, offline, CORS)
          msg = 'Minter unreachable at ' + minterBase +
            ' — is the minter service running? No session started, no credits used. (' + msg + ')';
        }
        setStatus(msg, 'error');
        sessionId = null;
      });
  }

  /* ---- LiveKit join ---------------------------------------------------------- */
  function joinLiveKit(LK, url, token) {
    room = new LK.Room();
    room.on(LK.RoomEvent.TrackSubscribed, function (track) { attachRemoteTrack(track); });
    room.on(LK.RoomEvent.TrackUnsubscribed, function (track) {
      if (track && track.kind === LK.Track.Kind.Video) {
        try { track.detach(); } catch (e) { /* already detached */ }
        showVideo(false);
        if (isLive) setStatus('Avatar video track ended. Session still open — press STOP to end it cleanly.', 'warn');
      } else if (track) {
        try { track.detach(); } catch (e) { /* already detached */ }
      }
    });
    // Data-channel hook: LiveAvatar FULL-mode speak/state events arrive on
    // topic "agent-control". Surfaced to the console only for now; the Room
    // can read them via window.RoomHeyGen if it wants speak state later.
    room.on(LK.RoomEvent.DataReceived, function (payload, participant, kind, topic) {
      if (topic !== 'agent-control') return;
      try {
        var text = new TextDecoder().decode(payload);
        var obj = JSON.parse(text);
        if (obj && obj.type) console.info('[room-heygen] agent-control event:', obj.type, obj);
      } catch (e) { /* non-JSON payload; ignore */ }
    });
    room.on(LK.RoomEvent.Disconnected, function () {
      if (isLive && !stopping) {
        setStatus('Disconnected from the LiveKit room. Ending the avatar session.', 'warn');
        stop('room-disconnected');
      }
    });
    return room.connect(url, token).then(function () {
      attachExistingTracks();
    }).catch(function (err) {
      var reason = err && err.message ? err.message : String(err);
      bestEffortSessionStop('livekit-connect-failed');
      sessionId = null;
      throw new Error('Could not join the LiveKit room: ' + reason + '. Session stopped on the minter.');
    });
  }

  /* ---- STOP ----------------------------------------------------------------- */
  function stop(reason) {
    if (!isLive && !isStarting && !sessionId && !room) return;
    stopping = true;
    stopKeepAlive();
    var sid = sessionId;
    var base = minterBase;
    var r = room;
    room = null;
    sessionId = null;
    isLive = false;
    isStarting = false;
    showVideo(false);
    if (audioEl) { try { audioEl.srcObject = null; } catch (e) { /* noop */ } }
    setButtons();
    if (r) {
      try {
        var p = r.disconnect();
        if (p && typeof p.catch === 'function') p.catch(function () { /* already gone */ });
      } catch (e) { /* already disconnected */ }
    }
    if (sid && base) {
      var prevBase = minterBase;
      minterBase = base; // keep for the stop call, then restore below
      bestEffortSessionStop(reason || 'user-stop').finally(function () {
        minterBase = prevBase;
        stopping = false;
      });
    } else {
      stopping = false;
    }
    setAvatarLine('No avatar assigned.');
    setStatus('Avatar stopped. Room untouched — nothing is streaming and no credits are being used.', 'info');
  }

  /* ---- Speak (data channel; exposed, NOT wired to UI, untested live) ------- */
  // Sends a FULL-mode speak request to the avatar over the LiveKit data
  // channel, topic "agent-control". Returns false when no avatar is live.
  // Payload shape per LiveAvatar docs: {type:"avatar.speak_text", text}.
  function speakText(text) {
    if (!isLive || !room || !room.localParticipant) return false;
    var clean = (text || '').trim();
    if (!clean) return false;
    try {
      var payload = new TextEncoder().encode(JSON.stringify({ type: 'avatar.speak_text', text: clean }));
      var p = room.localParticipant.publishData(payload, { reliable: true, topic: 'agent-control' });
      if (p && typeof p.catch === 'function') p.catch(function (e) { console.warn('[room-heygen] speak failed:', e); });
      return true;
    } catch (e) {
      console.warn('[room-heygen] speak failed:', e);
      return false;
    }
  }

  /* ---- Panel toggle ----------------------------------------------------------- */
  function wire() {
    videoEl = el('heygenVideo');
    audioEl = el('heygenAudio');
    minterInput = el('heygenMinterUrl');
    seatSelect = el('heygenSeat');
    startBtn = el('heygenStart');
    stopBtn = el('heygenStop');
    statusEl = el('heygenStatus');
    avatarLineEl = el('heygenAvatarLine');
    panelEl = el('heygenPanel');
    toggleBtn = el('heygenToggle');
    if (!videoEl || !startBtn || !stopBtn || !toggleBtn) return; // panel absent; nothing to do

    toggleBtn.addEventListener('click', function () {
      var open = panelEl.hidden;
      panelEl.hidden = !open;
      toggleBtn.setAttribute('aria-expanded', open ? 'true' : 'false');
      toggleBtn.textContent = open ? 'LIVE AVATAR — CLOSE' : 'LIVE AVATAR';
    });
    startBtn.addEventListener('click', start);
    stopBtn.addEventListener('click', function () { stop('user-stop'); });
    setButtons();

    window.addEventListener('beforeunload', function () {
      if (isLive && sessionId && minterBase) {
        try {
          navigator.sendBeacon(minterBase + '/api/session-stop',
            new Blob([JSON.stringify({ session_id: sessionId, reason: 'page-unload' })],
              { type: 'application/json' }));
        } catch (e) { /* best effort only */ }
      }
    });

    // Public handle for debugging and for the Room to call later.
    window.RoomHeyGen = {
      start: start,
      stop: function () { stop('user-stop'); },
      speakText: speakText,
      get state() {
        return {
          live: isLive,
          starting: isStarting,
          seat: currentSeat,
          session: sessionId ? shortId(sessionId) : null,
          avatarLine: avatarLineEl ? avatarLineEl.textContent : '',
        };
      },
    };
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', wire);
  } else {
    wire();
  }
})();
