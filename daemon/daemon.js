#!/usr/bin/env node

const fs = require('fs');
const http = require('http');
const os = require('os');
const path = require('path');
const crypto = require('crypto');
const RoonApi = require('node-roon-api');
const RoonApiTransport = require('node-roon-api-transport');
const RoonApiImage = require('node-roon-api-image');
const RoonApiBrowse = require('node-roon-api-browse');
const { roonNotFound, shouldDeferDiscovery, trackCoreConnections } = require('./lib/discovery');
const { decodePathSegment, hasValidToken, isAuthorizedRequest } = require('./lib/local-api');
const { numberOrNull, relativeVolumeChange, volumeOutputs, eachOutput } = require('./lib/volume');
const { plainBrowseText } = require('./lib/browse-text');
const { searchLibraryIndex } = require('./lib/library-search');
const { albumSearches, albumTracks, expandPlayingWork, isPlayingWork, sameText, trackPosition } = require('./lib/queue-works');
const { transferredZoneKeys, zoneKey } = require('./lib/zone-transfers');
const { normalizedNowPlaying, twoLineTextDiffers } = require('./lib/now-playing');

const VERSION = require('./package.json').version;

// The app holds the write end of this pipe. EOF also covers an unexpected app exit.
if (process.argv.includes('--app-managed')) {
  process.stdin.once('end', () => process.exit(0));
  process.stdin.resume();
}
const HTTP_PORT = 7878;
const NOW_PLAYING_CACHE_LIMIT = 100;
const APP_SUPPORT_DIR = path.join(os.homedir(), 'Library', 'Application Support', 'RoonVolume');
const SETTINGS_PATH = path.join(APP_SUPPORT_DIR, 'settings.json');
const ROON_STATE_PATH = path.join(APP_SUPPORT_DIR, 'roonstate.json');
const NOW_PLAYING_CACHE_PATH = path.join(APP_SUPPORT_DIR, 'now-playing.json');
const API_TOKEN_PATH = path.join(APP_SUPPORT_DIR, 'api-token');
const LEGACY_CONFIG_PATH = path.join(__dirname, 'config.json');
const LOG_PATH = path.join(os.homedir(), 'Library', 'Logs', 'roon-volume.log');
const DEBUG_LOGS = process.env.ROON_VOLUME_DEBUG === '1';

const DEFAULT_SETTINGS = {
  selectedZoneId: null,
  selectedOutputId: null,
  selectedZoneName: null,
  zoneMatchMode: 'exact',
  volumeStep: 5,
  openAtLogin: false,
  searchStreaming: false,
};

let settings = loadSettings();
let transport = null;
let imageService = null;
let browseService = null;
let coreName = null;
let paired = false;
// Null until the search for Roon starts, so "not found" waits for the search.
let unpairedSince = null;
let discoveryStarted = false;
let everPaired = false;
let activePairCount = 0;
let availableZones = new Map();
let lastNowPlayingByZone = new Map(Object.entries(readJson(NOW_PLAYING_CACHE_PATH, {})));
let inactiveSinceByZone = new Map();
let targetOutput = null;
let targetZone = null;
let targetVolume = null;
let targetMuted = false;
let targetZoneName = null;
let targetZoneState = 'stopped';
let targetNowPlaying = null;
let targetSource = 'saved';
let lastStartedZoneKey = null;
let transferredFromZoneKeys = new Set();

ensureAppSupport();
const apiToken = loadOrCreateApiToken();
migrateLegacyRoonState();

debugLog(`[daemon] Volume for Roon ${VERSION}`);
debugLog(`[daemon] app support: ${APP_SUPPORT_DIR}`);
debugLog(`[daemon] settings: ${SETTINGS_PATH}`);
debugLog(`[daemon] roon state: ${ROON_STATE_PATH}`);
debugLog(`[daemon] now-playing cache: ${NOW_PLAYING_CACHE_PATH}`);

function debugLog(message) {
  if (DEBUG_LOGS) {
    console.log(message);
  }
}

function ensureAppSupport() {
  fs.mkdirSync(APP_SUPPORT_DIR, { recursive: true, mode: 0o700 });
}

function readJson(filePath, fallback) {
  try {
    return JSON.parse(fs.readFileSync(filePath, 'utf8'));
  } catch (_) {
    return fallback;
  }
}

function writeJson(filePath, value) {
  ensureAppSupport();
  const temporaryPath = `${filePath}.${process.pid}.tmp`;
  try {
    fs.writeFileSync(temporaryPath, `${JSON.stringify(value, null, 2)}\n`, { mode: 0o600 });
    fs.renameSync(temporaryPath, filePath);
  } catch (err) {
    try {
      fs.rmSync(temporaryPath, { force: true });
    } catch (cleanupError) {
      console.error('[daemon] could not remove temporary file:', cleanupError.message);
    }
    throw err;
  }
}

function saveBackgroundState(filePath, value) {
  try {
    writeJson(filePath, value);
  } catch (err) {
    console.error(`[daemon] could not save ${path.basename(filePath)}:`, err.message);
  }
}

function loadOrCreateApiToken() {
  try {
    const existing = fs.readFileSync(API_TOKEN_PATH, 'utf8').trim();
    if (existing) {
      fs.chmodSync(API_TOKEN_PATH, 0o600);
      return existing;
    }
  } catch (_) {
    // Create the token below.
  }

  const token = crypto.randomBytes(32).toString('hex');
  fs.writeFileSync(API_TOKEN_PATH, `${token}\n`, { mode: 0o600 });
  return token;
}

function loadSettings() {
  const loaded = readJson(SETTINGS_PATH, null);
  const normalized = normalizeSettings(loaded || {});
  if (!loaded || JSON.stringify(loaded) !== JSON.stringify(normalized)) {
    writeJson(SETTINGS_PATH, normalized);
  }
  return normalized;
}

function normalizeSettings(value) {
  return {
    selectedZoneId: typeof value.selectedZoneId === 'string' ? value.selectedZoneId : null,
    selectedOutputId: typeof value.selectedOutputId === 'string' ? value.selectedOutputId : null,
    selectedZoneName: typeof value.selectedZoneName === 'string' ? value.selectedZoneName : null,
    zoneMatchMode: value.zoneMatchMode === 'contains' ? 'contains' : 'exact',
    volumeStep: Math.max(1, Math.min(25, Number(value.volumeStep) || DEFAULT_SETTINGS.volumeStep)),
    openAtLogin: !!value.openAtLogin,
    searchStreaming: !!value.searchStreaming,
  };
}

function migrateLegacyRoonState() {
  if (fs.existsSync(ROON_STATE_PATH)) return;
  const legacy = readJson(LEGACY_CONFIG_PATH, null);
  if (legacy && legacy.roonstate) {
    writeJson(ROON_STATE_PATH, legacy.roonstate);
    console.log(`[daemon] migrated Roon pairing state from ${LEGACY_CONFIG_PATH}`);
  }
}

function saveSettings(nextSettings) {
  const normalized = normalizeSettings({ ...settings, ...nextSettings });
  writeJson(SETTINGS_PATH, normalized);
  settings = normalized;
  refreshTargetZone();
  return safeSettings();
}

function safeSettings() {
  return {
    selectedZoneId: settings.selectedZoneId,
    selectedOutputId: settings.selectedOutputId,
    selectedZoneName: settings.selectedZoneName,
    zoneMatchMode: settings.zoneMatchMode,
    volumeStep: settings.volumeStep,
    openAtLogin: !!settings.openAtLogin,
    searchStreaming: !!settings.searchStreaming,
    settingsPath: SETTINGS_PATH,
  };
}

function zoneSummary(zone) {
  const output = preferredOutput(zone);
  const volume = output?.volume || null;
  const nowPlaying = normalizedNowPlaying(zone.now_playing) || lastNowPlayingByZone.get(zoneKey(zone)) || null;
  const key = zoneKey(zone);
  const inactiveSince = inactiveSinceByZone.get(key) || null;
  return {
    zone_id: zone.zone_id || null,
    display_name: zone.display_name || '',
    output_id: output ? output.output_id || null : null,
    output_name: output ? output.display_name || '' : '',
    state: zone.state || 'stopped',
    has_volume: !!volume,
    volume: numberOrNull(volume?.value),
    volume_type: volume?.type || null,
    volume_min: numberOrNull(volume?.min),
    volume_max: numberOrNull(volume?.max),
    volume_step: numberOrNull(volume?.step),
    is_muted: !!volume?.is_muted,
    is_previous_allowed: !!zone.is_previous_allowed,
    is_next_allowed: !!zone.is_next_allowed,
    track: nowPlaying?.track || '',
    artist: nowPlaying?.artist || '',
    album: nowPlaying?.album || '',
    subtitle: nowPlaying?.subtitle || nowPlaying?.artist || '',
    image_key: nowPlaying?.image_key || null,
    is_default: zoneMatchesSettings(zone),
    inactive_seconds: inactiveSince ? Math.max(0, Math.floor((Date.now() - inactiveSince) / 1000)) : 0,
  };
}

function rememberNowPlaying(zone) {
  const key = zoneKey(zone);
  const nowPlaying = normalizedNowPlaying(zone.now_playing);
  if (!key || !nowPlaying) return;
  const previous = lastNowPlayingByZone.get(key);
  if (previous
      && previous.track === nowPlaying.track
      && previous.artist === nowPlaying.artist
      && previous.subtitle === nowPlaying.subtitle
      && previous.image_key === nowPlaying.image_key) return;
  if (twoLineTextDiffers(zone.now_playing)) {
    // Radio and the like: worth seeing exactly what Roon sent.
    console.log('[now-playing] two- and three-line text differ in', zone.display_name || key,
      JSON.stringify({ two_line: zone.now_playing.two_line, three_line: zone.now_playing.three_line }));
  }
  lastNowPlayingByZone.set(key, nowPlaying);
  while (lastNowPlayingByZone.size > NOW_PLAYING_CACHE_LIMIT) {
    lastNowPlayingByZone.delete(lastNowPlayingByZone.keys().next().value);
  }
  saveBackgroundState(NOW_PLAYING_CACHE_PATH, Object.fromEntries(lastNowPlayingByZone));
}

function upsertZones(zones, trackPlaybackStart = true) {
  zones.forEach(zone => {
    const key = zoneKey(zone);
    if (!key) return;
    rememberNowPlaying(zone);
    const previous = availableZones.get(key);
    if (zone.state === 'playing') {
      inactiveSinceByZone.delete(key);
      transferredFromZoneKeys.delete(key);
    } else if (!inactiveSinceByZone.has(key)) {
      inactiveSinceByZone.set(key, Date.now());
    }
    availableZones.set(key, zone);
    if (trackPlaybackStart && zone.state === 'playing' && previous?.state !== 'playing') {
      lastStartedZoneKey = key;
    }
  });
  refreshTargetZone();
}

function removeZones(zones) {
  zones.forEach(zone => {
    const key = zoneKey(zone);
    if (key) availableZones.delete(key);
    if (key) inactiveSinceByZone.delete(key);
    if (key && key === lastStartedZoneKey) lastStartedZoneKey = null;
  });
  refreshTargetZone();
}

function zoneMatchesSettings(zone) {
  const output = preferredOutput(zone);
  const zoneId = zone.zone_id || null;
  const outputId = output ? output.output_id || null : null;
  const displayName = zone.display_name || '';
  const selectedName = settings.selectedZoneName || '';

  if (settings.selectedZoneId && zoneId === settings.selectedZoneId) return true;
  if (settings.selectedOutputId && outputId === settings.selectedOutputId) return true;
  if (!selectedName) return false;
  return settings.zoneMatchMode === 'contains'
    ? displayName.toLowerCase().includes(selectedName.toLowerCase())
    : displayName.toLowerCase() === selectedName.toLowerCase();
}

function preferredOutput(zone) {
  const outputs = zone.outputs || [];
  return outputs.find(output => output.volume) || outputs[0] || null;
}

function savedZone(zones = [...availableZones.values()]) {
  return zones.find(zoneMatchesSettings) || null;
}

function playingZones(zones = [...availableZones.values()]) {
  return zones.filter(zone => zone.state === 'playing');
}

function initializeLastStartedZone() {
  const activeZones = playingZones();
  const fallback = savedZone(activeZones);
  lastStartedZoneKey = zoneKey(fallback || activeZones[0] || {}) || null;
}

function refreshTargetZone() {
  const zones = [...availableZones.values()];
  const activeZones = playingZones(zones);
  const recentActiveZone = activeZones.find(zone => zoneKey(zone) === lastStartedZoneKey);
  const fallback = savedZone(zones);
  const zone = recentActiveZone || savedZone(activeZones) || activeZones[0] || fallback;
  targetSource = activeZones.includes(zone) ? 'playing' : 'saved';

  if (!zone) {
    targetOutput = null;
    targetZone = null;
    targetVolume = null;
    targetMuted = false;
    targetZoneName = null;
    targetZoneState = 'stopped';
    targetNowPlaying = null;
    return;
  }

  const output = preferredOutput(zone);
  targetZone = zone;
  targetZoneName = zone.display_name || '';
  targetZoneState = zone.state || 'stopped';
  targetOutput = output || null;

  if (output && output.volume) {
    targetVolume = output.volume.value;
    targetMuted = output.volume.is_muted;
  } else {
    targetVolume = null;
    targetMuted = false;
  }

  targetNowPlaying = normalizedNowPlaying(zone.now_playing) || lastNowPlayingByZone.get(zoneKey(zone)) || null;

}

function availableZoneSummaries() {
  return [...availableZones.values()]
    .map(zoneSummary)
    .sort((a, b) => a.display_name.localeCompare(b.display_name));
}

function setupNeeded() {
  const fallback = savedZone();
  return {
    daemon: false,
    roonAuthorization: !paired,
    roonNotFound: discoveryStarted && roonNotFound({ paired, connectedCores: coreConnections.open.size, unpairedSince }),
    zoneSelection: !(settings.selectedZoneId || settings.selectedOutputId || settings.selectedZoneName),
    zoneMissing: paired && !!(settings.selectedZoneId || settings.selectedOutputId || settings.selectedZoneName) && !fallback,
  };
}

function statusPayload() {
  const needed = setupNeeded();
  const activeZones = playingZones();
  return {
    version: VERSION,
    ok: paired && !!targetZone && !!targetOutput,
    paired,
    roon_connected: !!transport,
    core_name: coreName,
    discovery_started: discoveryStarted,
    cores_found: coreConnections.open.size,
    discovered_core_name: [...coreConnections.names.values()][0] || null,
    unpaired_seconds: !paired && unpairedSince !== null ? Math.round((Date.now() - unpairedSince) / 1000) : null,
    ever_paired: everPaired,
    selected_zone: {
      zone_id: targetZone ? targetZone.zone_id || null : null,
      output_id: targetOutput ? targetOutput.output_id || null : null,
      display_name: targetZoneName,
      found: !!targetZone,
      volume: targetVolume,
      volume_type: targetOutput?.volume?.type || null,
      volume_min: numberOrNull(targetOutput?.volume?.min),
      volume_max: numberOrNull(targetOutput?.volume?.max),
      volume_step: numberOrNull(targetOutput?.volume?.step),
      is_muted: targetMuted,
      state: targetZoneState,
      is_playing: targetZoneState === 'playing',
      track: targetNowPlaying?.track || '',
      artist: targetNowPlaying?.artist || '',
      image_key: targetNowPlaying?.image_key || null,
    },
    target_source: targetSource,
    playing_zone_count: activeZones.length,
    additional_playing_zone_count: Math.max(0, activeZones.length - 1),
    playing_zones: activeZones.map(zoneSummary).sort((a, b) => a.display_name.localeCompare(b.display_name)),
    transferred_from_zone_ids: [...transferredFromZoneKeys],
    settings: safeSettings(),
    available_zones: availableZoneSummaries(),
    setup_needed: needed,
    needs_setup: Object.values(needed).some(Boolean),
  };
}

const roon = new RoonApi({
  // Historical ID. Roon keys existing pairings to it, so do not rename it.
  extension_id: 'com.lawrencebrown.kef-volume',
  display_name: 'Volume for Roon',
  display_version: VERSION,
  publisher: 'Lawrence Brown',
  email: '',
  log_level: 'none',
  get_persisted_state: () => readJson(ROON_STATE_PATH, {}),
  set_persisted_state: state => saveBackgroundState(ROON_STATE_PATH, state || {}),

  core_paired: function (core) {
    activePairCount += 1;
    paired = true;
    unpairedSince = null;
    everPaired = true;
    coreName = core.display_name;
    console.log('[roon] paired with core:', core.display_name);
    transport = core.services.RoonApiTransport;
    imageService = core.services.RoonApiImage;
    browseService = core.services.RoonApiBrowse;
    libraryIndex = null;
    setTimeout(() => refreshLibraryIndex().catch(() => {}), 2000);

    transport.subscribe_zones(function (cmd, data) {
      if (cmd === 'Subscribed') {
        upsertZones(data.zones || [], false);
        initializeLastStartedZone();
        refreshTargetZone();
      }
      if (cmd === 'Changed') {
        const changedZones = data.zones_changed || [];
        const addedZones = data.zones_added || [];
        const removedZones = data.zones_removed || [];
        const transferredKeys = transferredZoneKeys(availableZones, changedZones, addedZones, removedZones);
        upsertZones([...changedZones, ...addedZones]);
        removeZones(removedZones);
        transferredKeys.forEach(key => transferredFromZoneKeys.add(key));
      }
    });
  },

  core_unpaired: function (core) {
    console.log('[roon] unpaired from core:', core.display_name);
    activePairCount = Math.max(0, activePairCount - 1);
    if (activePairCount === 0) {
      paired = false;
      unpairedSince = Date.now();
      transport = null;
      imageService = null;
      browseService = null;
      coreName = null;
      availableZones = new Map();
      transferredFromZoneKeys = new Set();
      refreshTargetZone();
    }
  },
});

roon.init_services({ required_services: [RoonApiTransport, RoonApiImage, RoonApiBrowse] });
const coreConnections = trackCoreConnections(roon, { log: (line) => console.log(line) });
everPaired = !shouldDeferDiscovery({ deferRequested: true, persistedState: readJson(ROON_STATE_PATH, {}) });

function startDiscovery() {
  if (!paired) unpairedSince = Date.now();
  if (discoveryStarted) return;
  discoveryStarted = true;
  console.log('[roon] searching for Roon core...');
  roon.start_discovery();
}

// Steps every output in the zone by the same amount, so grouped speakers keep
// their balance. The reported volume is the zone's main output.
function stepZoneVolume(zone, output, direction, callback) {
  const change = relativeVolumeChange(output.volume, direction, settings.volumeStep);
  const outputs = volumeOutputs(zone);
  eachOutput(outputs.length ? outputs : [output], (each, done) => {
    const eachChange = relativeVolumeChange(each.volume, direction, settings.volumeStep);
    transport.change_volume(each, eachChange.how, eachChange.value, done);
  }, err => callback(err, change));
}

function setZoneMute(zone, output, how, callback) {
  const outputs = volumeOutputs(zone);
  eachOutput(outputs.length ? outputs : [output], (each, done) => transport.mute(each, how, done), callback);
}

function changeVolume(delta, callback) {
  if (!transport || !targetOutput) {
    return callback({ error: 'Selected zone not found or Roon not connected' }, null);
  }
  stepZoneVolume(targetZone, targetOutput, delta, function (err, change) {
    if (err) return callback({ error: String(err) }, null);
    targetVolume = change.predicted;
    callback(null, { volume: targetVolume, is_muted: targetMuted, zone: targetZoneName });
  });
}

function toggleMute(callback) {
  if (!transport || !targetOutput) {
    return callback({ error: 'Selected zone not found or Roon not connected' }, null);
  }
  const how = targetMuted ? 'unmute' : 'mute';
  setZoneMute(targetZone, targetOutput, how, function (err) {
    if (err) return callback({ error: String(err) }, null);
    targetMuted = !targetMuted;
    callback(null, { volume: targetVolume, is_muted: targetMuted, zone: targetZoneName });
  });
}

function findZone(identifier) {
  return [...availableZones.values()].find(zone => {
    if (zone.zone_id === identifier) return true;
    return (zone.outputs || []).some(output => output.output_id === identifier);
  }) || null;
}

function controlZone(identifier, action, callback) {
  const zone = findZone(identifier);
  const output = zone ? preferredOutput(zone) : null;
  if (!transport || !zone || !output) {
    return callback({ error: 'Zone not found or Roon not connected' }, null);
  }

  if (action === 'previous' || action === 'next') {
    return transport.control(zone, action, err => {
      if (err) return callback({ error: String(err) }, null);
      callback(null, { zone: zone.display_name || '', state: zone.state || 'stopped' });
    });
  }

  if (action === 'playpause') {
    return transport.control(zone, 'playpause', err => {
      if (err) return callback({ error: String(err) }, null);
      callback(null, { zone: zone.display_name || '', state: zone.state || 'stopped' });
    });
  }

  if (action === 'mute') {
    const isMuted = !!output.volume?.is_muted;
    return setZoneMute(zone, output, isMuted ? 'unmute' : 'mute', err => {
      if (err) return callback({ error: String(err) }, null);
      callback(null, { zone: zone.display_name || '', volume: output.volume?.value ?? null, is_muted: !isMuted });
    });
  }

  return stepZoneVolume(zone, output, action === 'up' ? 1 : -1, (err, change) => {
    if (err) return callback({ error: String(err) }, null);
    callback(null, { zone: zone.display_name || '', volume: change.predicted, is_muted: !!output.volume?.is_muted });
  });
}

// A zone's queue, read once: subscribe, keep the first answer, unsubscribe.
const QUEUE_ITEM_LIMIT = 100;

function readZoneQueue(identifier) {
  return new Promise((resolve, reject) => {
    const zone = findZone(identifier);
    if (!transport || !zone) return reject(new Error('Zone not found or Roon not connected'));
    let settled = false;
    let subscription = null;
    const finish = (error, items) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      if (subscription) subscription.unsubscribe(() => {});
      if (error) reject(error); else resolve(items);
    };
    const timer = setTimeout(() => finish(new Error('Roon did not answer the queue request')), ROON_REQUEST_TIMEOUT_MS);
    subscription = transport.subscribe_queue(zone, QUEUE_ITEM_LIMIT, (response, body) => {
      if (response === 'Subscribed') {
        finish(null, (body?.items || []).map(item => ({
          id: item.queue_item_id,
          track: item.three_line?.line1 || item.two_line?.line1 || item.one_line?.line1 || '',
          artist: item.three_line?.line2 || item.two_line?.line2 || '',
          album: item.three_line?.line3 || '',
          image_key: item.image_key || null,
          length: numberOrNull(item.length),
        })));
      } else if (response !== 'Changed') {
        finish(new Error('Roon could not read the queue'));
      }
    });
  });
}

// The queue as people see it: a playing work opens into its songs to come.
async function readUpNext(identifier) {
  const items = await readZoneQueue(identifier);
  // Roon sends at most the limit asked for and no total, so a full list may
  // be longer.
  const truncated = items.length >= QUEUE_ITEM_LIMIT;
  const zone = findZone(identifier);
  const nowPlaying = normalizedNowPlaying(zone?.now_playing);
  const playing = nowPlaying && {
    ...nowPlaying,
    length: numberOrNull(zone.now_playing.length),
    seek: numberOrNull(zone.now_playing.seek_position),
  };
  if (!isPlayingWork(items, playing)) return { items, truncated };
  const tracks = await workAlbumTracks(playing);
  // Past the limit, how much of the time left is the work's is unknown.
  return { ...expandPlayingWork(items, playing, truncated ? null : numberOrNull(zone.queue_time_remaining), tracks), truncated };
}

// Song lists of albums whose works have played. A failed search is kept for
// a while too, so it is not repeated at every check.
const WORK_ALBUM_CACHE_LIMIT = 20;
const WORK_ALBUM_RETRY_MS = 5 * 60 * 1000;
const WORK_ALBUM_WAIT_MS = 6000;
const WORK_ALBUM_SESSION = 'up-next';
const workAlbums = new Map();
let workAlbumSearch = Promise.resolve();

function workAlbumTracks(playing) {
  const key = `${playing.album}|${playing.image_key}`;
  let entry = workAlbums.get(key);
  if (!entry || (entry.failedAt && Date.now() - entry.failedAt > WORK_ALBUM_RETRY_MS)) {
    entry = { failedAt: null };
    // One at a time: the searches share a browse position.
    entry.tracks = workAlbumSearch.then(() => findAlbumTracks(playing)).catch(() => null).then(tracks => {
      if (!tracks) entry.failedAt = Date.now();
      return tracks;
    });
    workAlbumSearch = entry.tracks;
    workAlbums.delete(key);
    workAlbums.set(key, entry);
    while (workAlbums.size > WORK_ALBUM_CACHE_LIMIT) workAlbums.delete(workAlbums.keys().next().value);
  }
  // A slow search shows the rest of the work as one row; the next check has it.
  let timer;
  const wait = new Promise(resolve => { timer = setTimeout(() => resolve(null), WORK_ALBUM_WAIT_MS); });
  return Promise.race([entry.tracks, wait]).finally(() => clearTimeout(timer));
}

// Finds the playing album in Roon's search and reads its songs. Only looks:
// it opens lists and never runs an action.
async function findAlbumTracks(playing) {
  const session = { hierarchy: 'search', multi_session_key: WORK_ALBUM_SESSION };
  const openList = async item => {
    const opened = await browseLevel({ ...session, item_key: item.item_key });
    if (opened.action !== 'list') return [];
    return loadBrowseItems('search', opened.list?.level, WORK_ALBUM_SESSION);
  };
  for (const input of albumSearches(playing.album, playing.artist)) {
    const found = await openSearch(input, undefined, WORK_ALBUM_SESSION);
    const category = found.find(item => item.title === 'Albums' && item.item_key);
    if (!category) continue;
    // The same title can be several editions; the one with this cover first.
    const albums = (await openList(category))
      .filter(item => item.hint === 'list' && sameText(plainBrowseText(item.title), playing.album))
      .sort((a, b) => (b.image_key === playing.image_key) - (a.image_key === playing.image_key));
    if (!albums.length) continue;
    let items = await openList(albums[0]);
    // A search result opens on a single entry, the album's edition, first.
    if (items.length === 1 && items[0].hint === 'list') items = await openList(items[0]);
    const tracks = albumTracks(items);
    if (trackPosition(tracks, playing.track) >= 0) return tracks;
  }
  return null;
}

function playFromQueueItem(identifier, queueItemId, callback) {
  const zone = findZone(identifier);
  if (!transport || !zone) return callback({ error: 'Zone not found or Roon not connected' });
  transport.play_from_here(zone, queueItemId, msg => {
    // No answer at all means the connection dropped.
    if (!msg || msg.name !== 'Success') return callback({ error: 'Roon could not play from that track' });
    callback(null, { ok: true });
  });
}

function sendZoneArtwork(res, identifier, expectedImageKey = null) {
  const zone = findZone(identifier);
  const imageKey = zone
    ? (zone.now_playing?.image_key || lastNowPlayingByZone.get(zoneKey(zone))?.image_key)
    : null;
  if (!imageService || !imageKey) {
    return respond(res, 404, { error: 'No art available' });
  }
  if (expectedImageKey && expectedImageKey !== imageKey) {
    return respond(res, 409, { error: 'Artwork changed' });
  }
  const headerKey = safeImageKey(imageKey);
  getRoonImage(imageKey, { scale: 'fit', width: 144, height: 144, format: 'image/jpeg' }).then(image => {
    res.writeHead(200, {
      'Content-Type': image.contentType,
      'Content-Length': image.body.length,
      'Cache-Control': 'no-store',
      ...(headerKey ? { 'X-Roon-Image-Key': headerKey } : {}),
    });
    res.end(image.body);
  }).catch(() => respond(res, 503, { error: 'Failed to fetch art' }));
}

// Roon answers browse and image requests in well under a second. If the Core
// stays connected but never answers one, give up so queued searches and image
// slots are not held forever.
const ROON_REQUEST_TIMEOUT_MS = 15000;

function withRoonTimeout(start, what) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error(`Roon did not answer the ${what} request`)), ROON_REQUEST_TIMEOUT_MS);
    start(
      value => { clearTimeout(timer); resolve(value); },
      error => { clearTimeout(timer); reject(error); },
    );
  });
}

function browseLevel(opts) {
  if (!browseService) return Promise.reject(new Error('Roon browse service not connected'));
  return withRoonTimeout((resolve, reject) => {
    browseService.browse(opts, (err, body) => {
      if (err) return reject(new Error(`Roon browse error: ${err}`));
      resolve(body || {});
    });
  }, 'browse');
}

function loadBrowsePage(hierarchy, offset, count, level, sessionKey) {
  if (!browseService) return Promise.reject(new Error('Roon browse service not connected'));
  const opts = { hierarchy, offset, count };
  if (level !== undefined) opts.level = level;
  if (sessionKey) opts.multi_session_key = sessionKey;
  return withRoonTimeout((resolve, reject) => {
    browseService.load(opts, (err, body) => {
      if (err) return reject(new Error(`Roon load error: ${err}`));
      resolve(body || {});
    });
  }, 'load');
}

// Image keys and content types come from whatever answered as a Core on the
// network. Only pass on values that are safe to put in a response header.
function safeImageKey(value) {
  return typeof value === 'string' && /^[A-Za-z0-9]{1,128}$/.test(value) ? value : null;
}

function safeImageType(value) {
  return typeof value === 'string' && /^image\/[a-z0-9.+-]{1,40}$/i.test(value) ? value : 'image/jpeg';
}

// Gets one image from Roon, with the same timeout as browse requests.
function getRoonImage(imageKey, options) {
  if (!imageService) return Promise.reject(new Error('Roon image service not connected'));
  return withRoonTimeout((resolve, reject) => {
    imageService.get_image(imageKey, options, (err, contentType, body) => {
      if (err || !body) return reject(new Error('Failed to fetch image'));
      resolve({ contentType: safeImageType(contentType), body });
    });
  }, 'image');
}

async function loadBrowseItems(hierarchy, level, sessionKey) {
  const first = await loadBrowsePage(hierarchy, 0, 100, level, sessionKey);
  const items = [...(first.items || [])];
  const total = first.list?.count ?? items.length;
  for (let offset = items.length; offset < total; offset += 100) {
    const page = await loadBrowsePage(hierarchy, offset, 100, level, sessionKey);
    items.push(...(page.items || []));
  }
  return items.filter(item => item && item.title && item.item_key);
}

async function findPlaylist(name, zoneOrOutputId = targetOutput?.output_id || targetZone?.zone_id) {
  if (!zoneOrOutputId) throw new Error('Selected zone not found or Roon not connected');
  await browseLevel({ hierarchy: 'playlists', pop_all: true, zone_or_output_id: zoneOrOutputId });
  const playlists = await loadBrowseItems('playlists');
  const playlist = playlists.find(item => item.title.toLowerCase() === name.toLowerCase());
  return { playlist, playlists };
}

function pickPlayAction(items) {
  return (
    items.find(item => /^play playlist$/i.test(item.title)) ||
    items.find(item => /^play now$/i.test(item.title)) ||
    items.find(item => /^play$/i.test(item.title)) ||
    items.find(item => /play/i.test(item.title) && (item.hint === 'action' || item.hint === 'action_list')) ||
    items.find(item => item.hint === 'action')
  );
}

async function invokeBrowseAction(item, zoneOrOutputId, hierarchy = 'playlists') {
  const selected = await browseLevel({
    hierarchy,
    item_key: item.item_key,
    zone_or_output_id: zoneOrOutputId,
  });

  if (selected.action !== 'list') return { selected, action: item };

  const nestedActions = await loadBrowseItems(hierarchy, selected.list?.level);
  const nestedAction = pickPlayAction(nestedActions);
  if (!nestedAction) {
    const error = new Error(`No play action found inside "${item.title}"`);
    error.actions = nestedActions.map(action => action.title);
    throw error;
  }

  const nestedSelected = await browseLevel({
    hierarchy,
    item_key: nestedAction.item_key,
    zone_or_output_id: zoneOrOutputId,
  });
  return { selected: nestedSelected, action: nestedAction };
}

async function playlistActions(name, zoneOrOutputId = targetOutput?.output_id || targetZone?.zone_id) {
  const { playlist, playlists } = await findPlaylist(name, zoneOrOutputId);
  if (!playlist) {
    const preview = playlists.slice(0, 20).map(item => item.title);
    const error = new Error(`Playlist "${name}" not found`);
    error.preview = preview;
    throw error;
  }

  const selected = await browseLevel({
    hierarchy: 'playlists',
    item_key: playlist.item_key,
    zone_or_output_id: zoneOrOutputId,
  });
  const actions = selected.action === 'list' ? await loadBrowseItems('playlists', selected.list?.level) : [];
  return { playlist, selected, actions };
}

// Playlists and random albums share browse positions with each other, so
// they run in the same queue as searches.
function playPlaylist(name, options) {
  return inSearchSession(() => playPlaylistNow(name, options));
}

async function playPlaylistNow(name, { zoneIdentifier = null } = {}) {
  const playbackZone = zoneIdentifier ? findZone(zoneIdentifier) : targetZone;
  const playbackOutput = playbackZone ? preferredOutput(playbackZone) : targetOutput;
  const zoneOrOutputId = playbackOutput?.output_id || playbackZone?.zone_id;
  if (!zoneOrOutputId) throw new Error('Selected zone not found or Roon not connected');
  const playbackZoneName = playbackZone?.display_name || targetZoneName;
  const { playlist, selected, actions } = await playlistActions(name, zoneOrOutputId);
  const action = pickPlayAction(actions);
  if (!action) {
    if (selected.action === 'message' && !selected.is_error) {
      return { playlist: playlist.title, action: selected.action, message: selected.message || '', zone: playbackZoneName };
    }
    throw new Error(`No play action found for playlist "${playlist.title}"`);
  }

  const { selected: played, action: playedAction } = await invokeBrowseAction(action, zoneOrOutputId);
  return { playlist: playlist.title, action: playedAction.title, result: played.action, message: played.message || '', zone: playbackZoneName };
}

// Roon keeps one browse position per hierarchy, so search steps run one at a time.
let searchQueue = Promise.resolve();
let searchGeneration = 0;
const SEARCH_SECTIONS = [['Artists', 3], ['Albums', 4], ['Tracks', 5]];
// Thumbnails show at 22 points, so 2x pixels for Retina displays.
const SEARCH_THUMBNAIL_SIZE = 44;

function inSearchSession(task) {
  const run = searchQueue.then(task, task);
  searchQueue = run.catch(() => {});
  return run;
}

function playbackTarget(zoneIdentifier) {
  const zone = zoneIdentifier ? findZone(zoneIdentifier) : targetZone;
  const output = zone ? preferredOutput(zone) : targetOutput;
  return { zoneOrOutputId: output?.output_id || zone?.zone_id || null, zoneName: zone?.display_name || targetZoneName };
}

async function openSearch(query, zoneOrOutputId, sessionKey) {
  const session = sessionKey ? { multi_session_key: sessionKey } : {};
  // Retry once if Roon answers before the result categories are ready.
  for (let attempt = 0; ; attempt += 1) {
    await browseLevel({ hierarchy: 'search', input: query, pop_all: true, zone_or_output_id: zoneOrOutputId, ...session });
    const root = await loadBrowsePage('search', 0, 20, undefined, sessionKey);
    const items = root.items || [];
    if (attempt > 0 || items.some(item => item.hint === 'list')) return items;
    await new Promise(resolve => setTimeout(resolve, 300));
  }
}

// Roon's own search, which also covers linked streaming services. Returns the
// first few artists, albums and tracks, or null when a newer search has started.
function searchRoon(query) {
  const generation = ++searchGeneration;
  return inSearchSession(async () => {
    if (generation !== searchGeneration) return null;
    const categories = await openSearch(query, playbackTarget().zoneOrOutputId);
    const sections = [];
    for (const [title, limit] of SEARCH_SECTIONS) {
      if (generation !== searchGeneration) return null;
      const category = categories.find(item => item.title === title && item.item_key);
      if (!category) continue;
      const list = await browseLevel({ hierarchy: 'search', item_key: category.item_key });
      const page = await loadBrowsePage('search', 0, limit + 3, list.list?.level);
      await browseLevel({ hierarchy: 'search', pop_levels: 1 });
      const items = (page.items || [])
        .map((item, index) => ({ item, index }))
        // Artists from streaming services with nothing to play are noise.
        .filter(({ item }) => item?.title && item.item_key && !(title === 'Artists' && /^0 /.test(item.subtitle || '')))
        .slice(0, limit)
        .map(({ item, index }) => ({
          title: plainBrowseText(item.title),
          // Tracks list every performer; the first is enough here.
          subtitle: title === 'Tracks' ? plainBrowseText(item.subtitle).split(', ')[0] : plainBrowseText(item.subtitle),
          image_key: item.image_key || null,
          index,
        }));
      if (items.length) sections.push({ title, source: 'search', items });
    }
    // Start loading the thumbnails now, so most are ready when the app asks.
    sections.forEach(section => section.items.forEach(item => {
      if (item.image_key) fetchImage(item.image_key, SEARCH_THUMBNAIL_SIZE).catch(() => {});
    }));
    return sections;
  });
}

// Follows an item's lists until Roon runs an action. A search result opens on
// a single entry first (an album's edition, or the track itself), then a play
// list such as "Play Album", then the action, such as "Play Now".
async function playBrowseItem(hierarchy, item, zoneOrOutputId, sessionKey) {
  const session = sessionKey ? { multi_session_key: sessionKey } : {};
  let selected = await browseLevel({ hierarchy, item_key: item.item_key, zone_or_output_id: zoneOrOutputId, ...session });
  let ranAction = false;
  for (let depth = 0; selected.action === 'list' && depth < 5; depth += 1) {
    const items = await loadBrowseItems(hierarchy, selected.list?.level, sessionKey);
    const onlyList = items.length === 1 && /^(list|action_list)$/.test(items[0].hint || '') ? items[0] : null;
    const next = pickPlayAction(items) || onlyList;
    if (!next) throw new Error(`No play action found for "${item.title}"`);
    selected = await browseLevel({ hierarchy, item_key: next.item_key, zone_or_output_id: zoneOrOutputId, ...session });
    // Browsing an action runs it. Roon may answer with a list again (the
    // actions it came from); following that would play the item again.
    if (next.hint === 'action') {
      ranAction = true;
      break;
    }
  }
  if (selected.action === 'list' && !ranAction) throw new Error(`No play action found for "${item.title}"`);
  if (selected.action === 'message' && selected.is_error) throw new Error(selected.message || 'Roon could not play this');
  return selected;
}

// Browse keys expire with each new search, so search again and check that the
// same item is still in the same place before playing it.
function playSearchResult({ query, section, index, title, zoneIdentifier = null }) {
  const { zoneOrOutputId, zoneName } = playbackTarget(zoneIdentifier);
  if (!zoneOrOutputId) return Promise.reject(new Error('Selected zone not found or Roon not connected'));
  searchGeneration += 1;
  return inSearchSession(async () => {
    const categories = await openSearch(query, zoneOrOutputId);
    const category = categories.find(item => item.title === section && item.item_key);
    if (!category) throw new Error(`No ${section.toLowerCase()} found for "${query}"`);
    const list = await browseLevel({ hierarchy: 'search', item_key: category.item_key, zone_or_output_id: zoneOrOutputId });
    const page = await loadBrowsePage('search', index, 1, list.list?.level);
    const item = page.items?.[0];
    if (!item?.item_key || plainBrowseText(item.title) !== title) throw new Error(`"${title}" is no longer in the search results`);
    const played = await playBrowseItem('search', item, zoneOrOutputId);
    console.log(`[search] played ${section.toLowerCase()} item; Roon answered "${played.action}"`);
    return { title, section, zone: zoneName, message: played.message || '' };
  });
}

// The library's artists and albums, kept in memory so searching them is
// instant and never reaches streaming services. Refreshed in the background.
const LIBRARY_SESSION = 'library-search';
// The index has its own browse session, so loading a large library does not
// hold up searches and plays in the queue.
const LIBRARY_INDEX_SESSION = 'library-index';
const LIBRARY_HIERARCHIES = { Artists: 'artists', Albums: 'albums' };
const LIBRARY_INDEX_MAX_AGE_MS = 10 * 60 * 1000;
let libraryIndex = null;
let libraryIndexLoading = null;

async function loadLibraryList(hierarchy) {
  const root = await browseLevel({ hierarchy, pop_all: true, multi_session_key: LIBRARY_INDEX_SESSION });
  const level = root.list?.level;
  const total = root.list?.count ?? 0;
  const items = [];
  for (let offset = 0; offset < total; offset += 100) {
    const page = await loadBrowsePage(hierarchy, offset, 100, level, LIBRARY_INDEX_SESSION);
    (page.items || []).forEach((item, position) => {
      if (!item?.title || !item.item_key || item.hint === 'header') return;
      items.push({
        title: plainBrowseText(item.title),
        subtitle: plainBrowseText(item.subtitle),
        image_key: item.image_key || null,
        index: offset + position,
      });
    });
  }
  return items;
}

function refreshLibraryIndex() {
  if (!libraryIndexLoading) {
    libraryIndexLoading = (async () => ({
      artists: await loadLibraryList('artists'),
      albums: await loadLibraryList('albums'),
      loadedAt: Date.now(),
    }))().then(index => {
      libraryIndex = index;
      console.log(`[search] library index: ${index.artists.length} artists, ${index.albums.length} albums`);
      return index;
    }).finally(() => { libraryIndexLoading = null; });
  }
  return libraryIndexLoading;
}

async function searchLibraryOnly(query) {
  const index = libraryIndex || await refreshLibraryIndex();
  if (Date.now() - index.loadedAt > LIBRARY_INDEX_MAX_AGE_MS) refreshLibraryIndex().catch(() => {});
  const sections = searchLibraryIndex(index, query).map(section => ({ ...section, source: 'library' }));
  sections.forEach(section => section.items.forEach(item => {
    if (item.image_key) fetchImage(item.image_key, SEARCH_THUMBNAIL_SIZE).catch(() => {});
  }));
  return sections;
}

// Plays an artist (shuffled) or album from the library lists. The list may
// have changed since the index was loaded, so check the name first.
function playLibraryResult({ section, index, title, zoneIdentifier = null }) {
  const hierarchy = LIBRARY_HIERARCHIES[section];
  if (!hierarchy) return Promise.reject(new Error(`Unknown library section "${section}"`));
  const { zoneOrOutputId, zoneName } = playbackTarget(zoneIdentifier);
  if (!zoneOrOutputId) return Promise.reject(new Error('Selected zone not found or Roon not connected'));
  return inSearchSession(async () => {
    const root = await browseLevel({ hierarchy, pop_all: true, multi_session_key: LIBRARY_SESSION, zone_or_output_id: zoneOrOutputId });
    const page = await loadBrowsePage(hierarchy, index, 1, root.list?.level, LIBRARY_SESSION);
    const item = page.items?.[0];
    if (!item?.item_key || plainBrowseText(item.title) !== title) {
      refreshLibraryIndex().catch(() => {});
      throw new Error(`"${title}" moved in the library; search again`);
    }
    const played = await playBrowseItem(hierarchy, item, zoneOrOutputId, LIBRARY_SESSION);
    console.log(`[search] played library ${section.toLowerCase()} item; Roon answered "${played.action}"`);
    return { title, section, zone: zoneName, message: played.message || '' };
  });
}

// Thumbnails for search results. Image keys name a fixed image, so a cached
// copy never goes stale.
const IMAGE_CACHE_LIMIT = 300;
const IMAGE_FETCH_LIMIT = 8;
const imageCache = new Map();
const imageRequests = new Map();
const imageWaiters = [];
let imageFetches = 0;

function fetchImage(imageKey, size) {
  const cacheKey = `${imageKey}@${size}`;
  const cached = imageCache.get(cacheKey);
  if (cached) {
    imageCache.delete(cacheKey);
    imageCache.set(cacheKey, cached);
    return Promise.resolve(cached);
  }
  if (imageRequests.has(cacheKey)) return imageRequests.get(cacheKey);
  const request = new Promise(resolve => {
    if (imageFetches < IMAGE_FETCH_LIMIT) resolve(); else imageWaiters.push(resolve);
  }).then(() => new Promise((resolve, reject) => {
    imageFetches += 1;
    const finish = () => {
      imageFetches -= 1;
      imageWaiters.shift()?.();
    };
    getRoonImage(imageKey, { scale: 'fill', width: size, height: size, format: 'image/jpeg' }).then(image => {
      finish();
      imageCache.set(cacheKey, image);
      while (imageCache.size > IMAGE_CACHE_LIMIT) imageCache.delete(imageCache.keys().next().value);
      resolve(image);
    }, error => {
      finish();
      reject(error);
    });
  })).finally(() => imageRequests.delete(cacheKey));
  imageRequests.set(cacheKey, request);
  return request;
}

// Waits a moment for the results' thumbnails and sends the ready ones inline,
// so rows appear with their artwork instead of filling in one by one. Any
// still loading after the wait are fetched by the app through /image.
const THUMBNAIL_WAIT_MS = 700;

// Returns copies, so the library index items are never changed.
async function attachThumbnails(sections) {
  const copies = sections.map(section => ({ ...section, items: section.items.map(item => ({ ...item })) }));
  const items = copies.flatMap(section => section.items).filter(item => item.image_key);
  const fetches = items.map(item => fetchImage(item.image_key, SEARCH_THUMBNAIL_SIZE).catch(() => null));
  await Promise.race([
    Promise.all(fetches),
    new Promise(resolve => setTimeout(resolve, THUMBNAIL_WAIT_MS)),
  ]);
  for (const item of items) {
    const image = imageCache.get(`${item.image_key}@${SEARCH_THUMBNAIL_SIZE}`);
    if (image) item.image = image.body.toString('base64');
  }
  return copies;
}

function playRandomAlbum(options) {
  return inSearchSession(() => playRandomAlbumNow(options));
}

async function playRandomAlbumNow({ zoneIdentifier = null } = {}) {
  const playbackZone = zoneIdentifier ? findZone(zoneIdentifier) : targetZone;
  const playbackOutput = playbackZone ? preferredOutput(playbackZone) : targetOutput;
  const zoneOrOutputId = playbackOutput?.output_id || playbackZone?.zone_id;
  if (!zoneOrOutputId) throw new Error('Selected zone not found or Roon not connected');

  const root = await browseLevel({ hierarchy: 'albums', pop_all: true, zone_or_output_id: zoneOrOutputId });
  const firstPage = await loadBrowsePage('albums', 0, 1);
  const albumCount = root.list?.count ?? firstPage.list?.count ?? 0;
  if (!albumCount) throw new Error('No albums found in the Roon library');

  let album = null;
  for (let attempt = 0; attempt < 12 && !album; attempt += 1) {
    const offset = Math.floor(Math.random() * albumCount);
    const page = await loadBrowsePage('albums', offset, 1);
    album = (page.items || []).find(item => item?.item_key && item?.title && item.hint !== 'header') || null;
  }
  if (!album) throw new Error('Could not select an album from the Roon library');
  const selected = await browseLevel({
    hierarchy: 'albums',
    item_key: album.item_key,
    zone_or_output_id: zoneOrOutputId,
  });
  const actions = selected.action === 'list'
    ? await loadBrowseItems('albums', selected.list?.level)
    : [];
  const action = pickPlayAction(actions);
  if (!action) {
    if (selected.action === 'message' && !selected.is_error) {
      return { album: album.title, action: selected.action, message: selected.message || '', zone: playbackZone?.display_name || targetZoneName };
    }
    throw new Error(`No play action found for album "${album.title}"`);
  }

  const { selected: played, action: playedAction } = await invokeBrowseAction(action, zoneOrOutputId, 'albums');
  return {
    album: album.title,
    action: playedAction.title,
    result: played.action,
    message: played.message || '',
    zone: playbackZone?.display_name || targetZoneName,
  };
}

function respond(res, statusCode, obj) {
  const body = JSON.stringify(obj);
  res.writeHead(statusCode, {
    'Content-Type': 'application/json',
    'Content-Length': Buffer.byteLength(body),
    'Cache-Control': 'no-store',
    'X-Content-Type-Options': 'nosniff',
  });
  res.end(body);
}

function readBody(req, callback) {
  const chunks = [];
  let length = 0;
  req.on('data', chunk => {
    chunks.push(chunk);
    length += chunk.length;
    if (length > 1024 * 1024) req.destroy();
  });
  req.on('end', () => {
    const body = Buffer.concat(chunks).toString('utf8');
    try {
      callback(null, body ? JSON.parse(body) : {});
    } catch (err) {
      callback(err);
    }
  });
}

// A request that throws gets a 500 instead of stopping the service.
const server = http.createServer((req, res) => {
  try {
    handleRequest(req, res);
  } catch (err) {
    console.error('[http] request failed:', err.message);
    if (!res.headersSent) respond(res, 500, { error: 'Internal error' });
    else res.destroy();
  }
});

function handleRequest(req, res) {
  const url = req.url.split('?')[0];

  if (!isAuthorizedRequest(req, apiToken)) {
    return respond(res, 401, { error: 'Unauthorized' });
  }

  if (req.method === 'GET' && url === '/health') {
    const health = { ok: true, version: VERSION, uptime_seconds: Math.round(process.uptime()) };
    // File locations only for the app, which holds the token.
    if (hasValidToken(req, apiToken)) {
      Object.assign(health, { settings_path: SETTINGS_PATH, roon_state_path: ROON_STATE_PATH, log_path: LOG_PATH });
    }
    return respond(res, 200, health);
  }

  if (req.method === 'GET' && url === '/status') return respond(res, 200, statusPayload());
  if (req.method === 'GET' && url === '/zones') return respond(res, 200, { zones: availableZoneSummaries() });
  if (req.method === 'GET' && url === '/settings') return respond(res, 200, safeSettings());

  if (req.method === 'GET' && url === '/playlists') {
    return inSearchSession(() => findPlaylist('')).then(({ playlists }) => {
      respond(res, 200, { playlists: playlists.map(item => ({ title: item.title, hint: item.hint || null })) });
    }).catch(err => respond(res, 503, { error: err.message }));
  }

  const playlistInspectMatch = url.match(/^\/playlist-actions\/(.+)$/);
  if (req.method === 'GET' && playlistInspectMatch) {
    const name = decodePathSegment(playlistInspectMatch[1]);
    if (name === null) return respond(res, 400, { error: 'Invalid playlist name' });
    return inSearchSession(() => playlistActions(name)).then(result => {
      respond(res, 200, {
        playlist: result.playlist.title,
        selected_action: result.selected.action,
        list: result.selected.list ? {
          title: result.selected.list.title,
          count: result.selected.list.count,
          level: result.selected.list.level,
          hint: result.selected.list.hint || null,
        } : null,
        message: result.selected.message || '',
        actions: result.actions.map(item => ({ title: item.title, hint: item.hint || null })),
      });
    }).catch(err => respond(res, err.preview ? 404 : 503, { error: err.message, preview: err.preview || undefined }));
  }

  const playlistPlayMatch = url.match(/^\/play-playlist\/(.+)$/);
  if (req.method === 'POST' && playlistPlayMatch) {
    const name = decodePathSegment(playlistPlayMatch[1]);
    if (name === null) return respond(res, 400, { error: 'Invalid playlist name' });
    const searchParams = new URL(req.url, 'http://localhost').searchParams;
    const zoneIdentifier = searchParams.get('zone');
    return playPlaylist(name, { zoneIdentifier }).then(result => {
      respond(res, 200, result);
    }).catch(err => respond(res, 503, { error: err.message }));
  }

  if (req.method === 'POST' && url === '/play-search-result') {
    return readBody(req, (err, body) => {
      if (err || typeof body?.query !== 'string' || typeof body?.section !== 'string'
          || typeof body?.title !== 'string' || !Number.isInteger(body?.index) || body.index < 0) {
        return respond(res, 400, { error: 'Expected query, section, index and title' });
      }
      const zoneIdentifier = typeof body.zone === 'string' ? body.zone : null;
      const play = body.source === 'library' ? playLibraryResult : playSearchResult;
      play({ ...body, zoneIdentifier })
        .then(result => respond(res, 200, result))
        .catch(error => {
          // The message can name what was searched for, so keep it out of the log.
          console.log(`[search] could not play a ${body.section.toLowerCase()} result`);
          respond(res, 503, { error: error.message });
        });
    });
  }

  if (req.method === 'POST' && url === '/play-random-album') {
    const zoneIdentifier = new URL(req.url, 'http://localhost').searchParams.get('zone');
    return playRandomAlbum({ zoneIdentifier }).then(result => {
      respond(res, 200, result);
    }).catch(err => respond(res, 503, { error: err.message }));
  }

  // Starts the search for Roon, or restarts the "not found" timer for Try Again.
  if (req.method === 'POST' && url === '/discovery/start') {
    startDiscovery();
    return respond(res, 200, { ok: true, discovery_started: discoveryStarted });
  }

  if (req.method === 'POST' && url === '/settings') {
    return readBody(req, (err, body) => {
      if (err) return respond(res, 400, { error: 'Invalid JSON body' });
      try {
        return respond(res, 200, saveSettings(body));
      } catch (err) {
        console.error('[daemon] could not save settings:', err.message);
        return respond(res, 500, { error: 'Could not save settings' });
      }
    });
  }

  if (req.method === 'POST' && url === '/transfer') {
    return readBody(req, (err, body) => {
      if (err || !body?.from || !body.to || body.from === body.to) {
        return respond(res, 400, { error: 'Choose two different zones' });
      }
      const zones = [...availableZones.values()];
      const from = zones.find(zone => zone.zone_id === body.from);
      const to = zones.find(zone => zone.zone_id === body.to);
      if (!paired || !transport || !from || !to) {
        return respond(res, 409, { error: 'Zone unavailable' });
      }
      if (to.state === 'playing' && body.confirmed !== true) {
        return respond(res, 200, { needsConfirmation: true });
      }
      return transport.transfer_zone(from, to, error => {
        if (error) return respond(res, 503, { error: 'Transfer failed' });
        respond(res, 200, { ok: true });
      });
    });
  }

  const zoneQueueMatch = url.match(/^\/zone\/([^/]+)\/(queue|play-from-here)$/);
  if (zoneQueueMatch) {
    const identifier = decodePathSegment(zoneQueueMatch[1]);
    if (identifier === null) return respond(res, 400, { error: 'Invalid zone' });
    if (req.method === 'GET' && zoneQueueMatch[2] === 'queue') {
      return readUpNext(identifier)
        .then(upNext => respond(res, 200, upNext))
        .catch(err => respond(res, 503, { error: err.message }));
    }
    if (req.method === 'POST' && zoneQueueMatch[2] === 'play-from-here') {
      return readBody(req, (bodyError, body) => {
        if (bodyError) return respond(res, 400, { error: 'Invalid body' });
        const queueItemId = Number(body?.queue_item_id);
        if (!Number.isInteger(queueItemId)) return respond(res, 400, { error: 'Missing queue_item_id' });
        playFromQueueItem(identifier, queueItemId, (err, data) => respond(res, err ? 503 : 200, err || data));
      });
    }
    return respond(res, 405, { error: 'Method not allowed' });
  }

  const zoneControlMatch = url.match(/^\/zone\/([^/]+)\/(playpause|previous|next|down|mute|up)$/);
  if (req.method === 'POST' && zoneControlMatch) {
    const identifier = decodePathSegment(zoneControlMatch[1]);
    if (identifier === null) return respond(res, 400, { error: 'Invalid zone' });
    const action = zoneControlMatch[2];
    return controlZone(identifier, action, (err, data) => respond(res, err ? 503 : 200, err || data));
  }

  if (req.method === 'POST' && url === '/playpause') {
    if (!transport || !targetZone) return respond(res, 503, { error: 'Selected zone not found or Roon not connected' });
    transport.control(targetZone, 'playpause', function (err) {
      if (err) return respond(res, 503, { error: String(err) });
      respond(res, 200, { state: targetZoneState, zone: targetZoneName });
    });
    return;
  }

  if (req.method === 'POST' && url === '/mute') {
    return toggleMute((err, data) => respond(res, err ? 503 : 200, err || data));
  }
  if (req.method === 'POST' && url === '/up') {
    return changeVolume(+settings.volumeStep, (err, data) => respond(res, err ? 503 : 200, err || data));
  }
  if (req.method === 'POST' && url === '/down') {
    return changeVolume(-settings.volumeStep, (err, data) => respond(res, err ? 503 : 200, err || data));
  }

  if (req.method !== 'GET') return respond(res, 405, { error: 'Method not allowed' });

  if (url === '/search') {
    const query = (new URL(req.url, 'http://localhost').searchParams.get('q') || '').trim();
    if (query.length < 2 || query.length > 100) return respond(res, 400, { error: 'Search needs 2 to 100 characters' });
    const search = settings.searchStreaming ? searchRoon : searchLibraryOnly;
    return search(query).then(async sections => {
      if (sections) sections = await attachThumbnails(sections);
      respond(res, 200, sections ? { query, sections } : { query, superseded: true });
    }).catch(err => respond(res, 503, { error: err.message }));
  }

  const imageMatch = url.match(/^\/image\/([A-Za-z0-9]+)$/);
  if (imageMatch) {
    const requested = Number(new URL(req.url, 'http://localhost').searchParams.get('size')) || 64;
    const size = Math.min(512, Math.max(16, Math.round(requested)));
    return fetchImage(imageMatch[1], size).then(image => {
      res.writeHead(200, {
        'Content-Type': image.contentType,
        'Content-Length': image.body.length,
        'Cache-Control': 'public, max-age=31536000, immutable',
      });
      res.end(image.body);
    }).catch(err => respond(res, 503, { error: err.message }));
  }

  const zoneArtMatch = url.match(/^\/zone-art\/([^/]+)$/);
  if (zoneArtMatch) {
    const expectedImageKey = new URL(req.url, 'http://localhost').searchParams.get('image_key');
    const identifier = decodePathSegment(zoneArtMatch[1]);
    if (identifier === null) return respond(res, 400, { error: 'Invalid zone' });
    return sendZoneArtwork(res, identifier, expectedImageKey);
  }

  if (url === '/volume') {
    if (targetVolume === null) {
      return respond(res, targetZone && targetOutput ? 200 : 503, {
        volume: null,
        is_muted: targetMuted,
        zone: targetZoneName,
        warning: 'Volume not yet known',
        connected: !!transport,
        paired,
        zone_found: !!targetZone,
      });
    }
    return respond(res, 200, { volume: targetVolume, is_muted: targetMuted, zone: targetZoneName });
  }

  if (url === '/nowplaying') {
    return respond(res, 200, {
      is_playing: targetZoneState === 'playing',
      zone: targetZoneName,
      track: targetNowPlaying ? targetNowPlaying.track : '',
      artist: targetNowPlaying ? targetNowPlaying.artist : '',
      image_key: targetNowPlaying ? targetNowPlaying.image_key : null,
    });
  }

  if (url === '/art') {
    if (!targetZone) return respond(res, 404, { error: 'No art available' });
    return sendZoneArtwork(res, targetZone.zone_id);
  }

  respond(res, 404, { error: 'Unknown endpoint' });
}

// Log anything that would otherwise stop the service silently. The app starts
// a new copy on its next check.
process.on('uncaughtException', err => {
  console.error('[daemon] unexpected error:', err.stack || err.message);
  process.exit(1);
});
process.on('unhandledRejection', err => {
  console.error('[daemon] unhandled rejection:', err?.stack || err);
});

server.on('error', err => {
  console.error(`[http] failed to listen on 127.0.0.1:${HTTP_PORT}: ${err.message}`);
  process.exit(1);
});

server.listen(HTTP_PORT, '127.0.0.1', () => {
  console.log(`[http] listening on http://127.0.0.1:${HTTP_PORT}`);
  const deferRequested = process.argv.includes('--defer-discovery');
  if (shouldDeferDiscovery({ deferRequested, persistedState: readJson(ROON_STATE_PATH, {}) })) {
    console.log('[roon] waiting for the setup window before searching for Roon');
  } else {
    startDiscovery();
  }
});
