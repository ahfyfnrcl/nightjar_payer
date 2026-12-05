/* Run with: node --test tools/service-tests.cjs
 * Runs actual service sources using mocked HarmonyOS APIs, not a device decoder.
 * Set TYPESCRIPT_PATH if DevEco Studio is installed in a different location.
 */
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const candidates = [
  process.env.TYPESCRIPT_PATH,
  path.resolve(path.dirname(process.execPath), '../../sdk/default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'),
  'typescript',
].filter(Boolean);
let ts;
for (const candidate of candidates) {
  try { ts = require(candidate); break; } catch (_) { /* Try the next installation. */ }
}
if (!ts) throw new Error('Set TYPESCRIPT_PATH to the TypeScript module installed with your SDK.');
const root = path.resolve(__dirname, '../entry/src/main/ets');
function load(relative, mocks = {}, globals = {}) {
  const cache = new Map();
  function loadFile(filename) {
    if (cache.has(filename)) return cache.get(filename).exports;
    const output = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
      compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS },
      fileName: filename.replace(/\.ets$/, '.ts'),
    }).outputText;
    const module = { exports: {} };
    cache.set(filename, module);
    new Function('require', 'module', 'exports', ...Object.keys(globals), output)((name) => {
      if (name in mocks) return mocks[name];
      if (name.startsWith('.')) return loadFile(path.resolve(path.dirname(filename), name + '.ets'));
      throw new Error('Unmocked native module: ' + name);
    }, module, module.exports, ...Object.values(globals));
    return module.exports;
  }
  return loadFile(path.resolve(root, relative + '.ets'));
}
const utils = load('utils/MusicUtils');
test('formatTime handles zero, long tracks, negatives and non-finite values', () => {
  for (const [input, expected] of [[0, '0:00'], [61001, '1:01'], [3600000, '60:00'], [-1000, '0:00'], [NaN, '0:00'], [Infinity, '0:00']]) {
    assert.equal(utils.formatTime(input), expected);
  }
});
test('server normalization preserves reverse proxy paths and accepts LAN HTTP', () => {
  assert.equal(utils.normalizeServerUrl(' https://music.example.com/navidrome/rest/ '), 'https://music.example.com/navidrome');
  assert.equal(utils.normalizeServerUrl('http://192.168.1.10:4533/'), 'http://192.168.1.10:4533');
  assert.equal(utils.normalizeServerUrl('music.example.com/navidrome/'), 'https://music.example.com/navidrome');
  assert.deepEqual(utils.serverUrlCandidates('music.example.com:4533'), ['https://music.example.com:4533', 'http://music.example.com:4533']);
  assert.deepEqual(utils.serverUrlCandidates('http://192.168.1.10:4533'), ['http://192.168.1.10:4533']);
  assert.deepEqual(utils.serverUrlCandidates('https://music.example.com'), ['https://music.example.com']);
});
test('reject malformed or credential-bearing server URLs', () => {
  for (const value of ['', 'ftp://example.com', 'https://user:pass@example.com', 'https://example.com/?t=secret', 'https://example.com/#fragment', 'https://']) {
    assert.throws(() => utils.normalizeServerUrl(value));
  }
});
function navHarness(responses, transport) {
  const requests = [];
  let destroyed = 0;
  const { NavidromeClient } = load('services/NavidromeClient', {
    '@kit.NetworkKit': { http: {
      RequestMethod: { GET: 'GET' }, HttpDataType: { STRING: 'STRING' },
      createHttp: () => ({
        async request(url) {
          requests.push(new URL(url));
          if (transport) return await transport(url);
          const next = responses.shift();
          if (next instanceof Error) throw next;
          return next || { responseCode: 200, result: '{"subsonic-response":{"status":"ok"}}' };
        },
        destroy() { destroyed++; },
      }),
    } },
    '@kit.CryptoArchitectureKit': { cryptoFramework: {
      createRandom: () => ({ generateRandom: async () => ({ data: new Uint8Array(16).fill(1) }) }),
      createMd: (algorithm) => {
        assert.equal(algorithm, 'MD5');
        const hash = crypto.createHash('md5');
        return { update: async ({ data }) => { hash.update(data); }, digest: async () => ({ data: hash.digest() }) };
      },
    } },
    '@kit.ArkTS': { util: { TextEncoder: class { encodeInto(value) { return Buffer.from(value); } } } },
  });
  return { client: new NavidromeClient(), requests, destroyed: () => destroyed };
}

test('Subsonic token authentication never sends plaintext password', async () => {
  const harness = navHarness([]);
  await harness.client.connect('https://music.example.com/navidrome', '张 三', 'topsecret');
  const url = harness.requests[0];
  assert.equal(url.pathname, '/navidrome/rest/ping.view');
  assert.equal(url.searchParams.get('u'), '张 三');
  assert.equal(url.searchParams.get('t'), crypto.createHash('md5').update('topsecret' + '01'.repeat(16)).digest('hex'));
  assert.equal(url.searchParams.has('p'), false);
  assert.equal(url.href.includes('topsecret'), false);
  assert.equal(harness.destroyed(), 1);
});
test('remote songs map into shared Track model and encode pagination/search/artwork IDs', async () => {
  const harness = navHarness([
    undefined,
    { responseCode: 200, result: JSON.stringify({ 'subsonic-response': { status: 'ok', searchResult3: { song: [
      { id: 'id&2', title: '晚风', duration: 123, coverArt: 'cover&2' },
    ] } } }) },
  ]);
  await harness.client.connect('https://music.example.com', 'user', 'pass');
  const tracks = await harness.client.songs('夜 & 海', 100);
  assert.equal(harness.requests[1].searchParams.get('query'), '夜 & 海');
  assert.equal(harness.requests[1].searchParams.get('songOffset'), '100');
  assert.equal(tracks[0].duration, 123000);
  assert.equal(tracks[0].artist, '未知歌手');
  assert.equal(new URL(tracks[0].uri).searchParams.get('id'), 'id&2');
  assert.equal(new URL(tracks[0].cover).searchParams.get('id'), 'cover&2');
  assert.equal(harness.destroyed(), 2);
});
test('authentication, HTTP, malformed JSON and network failures release requests', async () => {
  for (const response of [
    { responseCode: 401, result: '' },
    { responseCode: 200, result: '{"subsonic-response":{"status":"failed","error":{"code":40,"message":"Wrong credentials"}}}' },
    { responseCode: 200, result: '<html>proxy error</html>' },
    new Error('Network unavailable'),
  ]) {
    const harness = navHarness([response]);
    await assert.rejects(harness.client.connect('https://music.example.com', 'user', 'pass'));
    assert.equal(harness.destroyed(), 1);
  }
});
function playerHarness(options = {}) {
  const players = [];
  const { MusicPlayer } = load('services/MusicPlayer', {
    '@kit.MediaKit': { media: {
      SeekMode: { SEEK_CLOSEST: 2 },
      BufferingInfoType: { BUFFERING_START: 1, BUFFERING_END: 2, BUFFERING_PERCENT: 3, CACHED_DURATION: 4 },
      PlaybackInfoKey: { BUFFER_DURATION: 'buffer_duration' },
      async createAVPlayer() {
        const handlers = {};
        const player = {
          state: 'idle', duration: 180000, releaseCount: 0, currentTime: 0,
          on(name, handler) { handlers[name] = handler; },
          async emit(state) { this.state = state; await handlers.stateChange?.(state); },
          async prepare() { await this.emit('prepared'); },
          async play() { await this.emit('playing'); },
          async pause() { await this.emit('paused'); },
          async release() { this.releaseCount++; this.state = 'released'; },
          async getPlaybackInfo() { return options.playbackInfo ? await options.playbackInfo() : {}; },
          seek(value) {
            this.seekValue = value;
            this.currentTime = value;
            if (!options.manualSeekDone) { this.seekDone(value); }
          },
          seekDone(value) { this.currentTime = value; handlers.seekDone?.(value); },
          async setMediaSource(source) {
            if (options.failMediaSource) { throw new Error('media source rejected'); }
            this.mediaSource = source;
          },
          async setPlaybackStrategy(strategy) {
            this.playbackStrategy = strategy;
            if (options.failPlaybackStrategy) { throw new Error('playback strategy rejected'); }
          },
          async getLoadedTimeRanges() {
            if (options.failLoadedRanges) { throw new Error('loaded ranges unsupported'); }
            if (!options.loadedRanges) { return []; }
            return typeof options.loadedRanges === 'function' ? await options.loadedRanges(this) : options.loadedRanges;
          },
          set url(value) { this.urlValue = value; },
          time(value) { this.currentTime = value; handlers.timeUpdate?.(value); },
          buffering(infoType, value) { handlers.bufferingUpdate?.(infoType, value); },
          fail() { handlers.error?.(new Error('decoder error')); },
        };
        players.push(player);
        return player;
      },
    } },
    '@kit.AudioKit': { audio: { StreamUsage: { STREAM_USAGE_MUSIC: 1 } } },
    '@kit.PerformanceAnalysisKit': { hilog: { info() {}, warn() {}, error() {} } },
  });
  return { engine: new MusicPlayer(), players };
}
const track = (id) => ({ id, uri: 'https://music.example.com/stream', duration: 180000 });
test('player prepares, starts, pauses, resumes, seeks and reports completion', async () => {
  const { engine, players } = playerHarness();
  const states = [];
  let completed = 0;
  engine.onChange = (state) => states.push(state);
  engine.onCompleted = () => completed++;
  await engine.play(track('a'));
  await players[0].emit('initialized');
  assert.equal(states.at(-1).playing, true);
  players[0].time(3000);
  assert.equal(states.at(-1).position, 3000);
  await engine.toggle();
  assert.equal(states.at(-1).playing, false);
  await engine.toggle();
  assert.equal(states.at(-1).playing, true);
  engine.seek(900000);
  assert.equal(players[0].seekValue, 180000);
  await players[0].emit('completed');
  assert.equal(completed, 1);
  await engine.release();
  assert.equal(players[0].releaseCount, 1);
});
test('rapid online track changes skip obsolete loads and ignore released player events', async () => {
  const { engine, players } = playerHarness();
  await Promise.all([engine.play(track('a')), engine.play(track('b')), engine.play(track('c'))]);
  assert.equal(players.length, 1);
  assert.equal(players[0].urlValue, 'https://music.example.com/stream');
  await players[0].emit('initialized');
  await engine.play(track('d'));
  assert.equal(players[0].releaseCount, 1);
  let changes = 0;
  engine.onChange = () => changes++;
  players[0].time(7777);
  assert.equal(changes, 0, 'released player events must not update current track');
  await engine.release();
  assert.equal(players[1].releaseCount, 1);
});

test('decoder errors clear loading and reach the UI error handler', async () => {
  const { engine, players } = playerHarness();
  const states = [];
  const errors = [];
  engine.onChange = (state) => states.push(state);
  engine.onError = (message) => errors.push(message);
  await engine.play(track('a'));
  players[0].fail();
  assert.equal(states.at(-1).loading, false);
  assert.equal(errors.length, 1);
  await engine.release();
});
test('preferences persist app settings only; media library is never stored locally', async () => {
  const values = new Map();
  let flushes = 0;
  const { LibraryStore } = load('services/LibraryStore', {
    '@kit.AbilityKit': {},
    '@kit.ArkData': { preferences: { getPreferencesSync: () => ({
      getSync: (key, fallback) => values.get(key) ?? fallback,
      put: async (key, value) => values.set(key, value),
      flush: async () => { flushes++; },
    }) } },
  });
  const store = new LibraryStore({});
  assert.equal(store.read('favorites', '[]'), '[]');
  await store.write('server', '{"url":"https://music.example.com","username":"user"}');
  assert.equal(store.read('server'), '{"url":"https://music.example.com","username":"user"}');
  assert.equal(flushes, 1);
  assert.equal(typeof store.importAudio, 'undefined');
  assert.equal(typeof store.tracks, 'undefined');
});

function windowHarness(failure) {
  const calls = [];
  const warnings = [];
  const storage = new Map();
  const listeners = new Set();
  const areas = [
    { topRect: { height: 90 }, bottomRect: { height: 0 } },
    { topRect: { height: 108 }, bottomRect: { height: 0 } },
    { topRect: { height: 0 }, bottomRect: { height: 72 } },
  ];
  const mainWindow = {
    async setWindowLayoutFullScreen(value) {
      calls.push(['fullscreen', value]);
      if (failure === 'fullscreen') throw new Error('fullscreen unavailable');
    },
    async setWindowSystemBarProperties(value) {
      calls.push(['bars', value]);
      if (failure === 'bars') throw new Error('system bars unavailable');
    },
    getWindowAvoidArea(type) { return areas[type]; },
    on(name, callback) { if (name === 'avoidAreaChange') listeners.add(callback); },
    off(name, callback) { if (name === 'avoidAreaChange') listeners.delete(callback); },
  };
  const stage = {
    async getMainWindow() { return mainWindow; },
    loadContent(url, callback) { calls.push(['load', url]); callback?.({ code: 0 }); },
  };
  class UIAbility {}
  const playbackRuntime = {
    configure(context) { calls.push(['playback-configure', context]); },
    async shutdown() { calls.push(['playback-shutdown']); },
    setForeground(value) { calls.push(['playback-foreground', value]); },
  };
  const { default: EntryAbility } = load('entryability/EntryAbility', {
    '@kit.AbilityKit': {
      UIAbility,
      AbilityConstant: {},
      ConfigurationConstant: { ColorMode: { COLOR_MODE_DARK: 0 } },
    },
    '@kit.PerformanceAnalysisKit': { hilog: {
      info() {}, warn() { warnings.push([...arguments]); }, error() {},
    } },
    '@kit.ArkUI': { window: {
      AvoidAreaType: { TYPE_SYSTEM: 0, TYPE_CUTOUT: 1, TYPE_NAVIGATION_INDICATOR: 2 },
    } },
    '@kit.CoreFileKit': { fileIo: { OpenMode: { CREATE: 1, WRITE_ONLY: 2, TRUNC: 4 }, readTextSync() { throw new Error('missing'); } } },
    '../services/MaterialPolicy': { navigationMaterialType: () => 101 },
    '../services/PlaybackRuntime': { playbackRuntime },
    '../services/LibraryStore': { LibraryStore: class { read() { return 'false'; } async write() {} } },
  }, {
    AppStorage: {
      setOrCreate(key, value) { storage.set(key, value); },
      get(key) { return storage.get(key); },
    },
  });
  const ability = new EntryAbility();
  ability.context = {
    abilityInfo: { bundleName: 'com.nightjar.player', name: 'EntryAbility' },
    getApplicationContext() { return { setColorMode() {} }; },
  };
  return { ability, stage, mainWindow, calls, warnings, storage, areas,
    emitAreaChange(type) { for (const listener of listeners) listener({ type }); },
    hasListener() { return listeners.size > 0; } };
}
test('immersive window is configured before page load with transparent system bars', async () => {
  const h = windowHarness();
  h.ability.onWindowStageCreate(h.stage);
  await new Promise((resolve) => setImmediate(resolve));
  assert.deepEqual(h.calls.map(([name]) => name), ['fullscreen', 'bars', 'load']);
  assert.equal(h.calls[0][1], true);
  const properties = h.calls[1][1];
  assert.equal(properties.navigationBarColor, '#00000000');
  assert.equal(properties.statusBarColor, '#00000000');
  assert.equal(properties.statusBarContentColor, '#000000');
  assert.equal(properties.navigationBarContentColor, '#000000');
  assert.equal(h.calls[2][1], 'pages/Index');
});
test('unsupported immersive APIs do not prevent the page from loading', async () => {
  for (const failure of ['fullscreen', 'bars']) {
    const h = windowHarness(failure);
    h.ability.onWindowStageCreate(h.stage);
    await new Promise((resolve) => setImmediate(resolve));
    assert.equal(h.calls.at(-1)[0], 'load');
    assert.equal(h.warnings.length, 1);
  }
});

test('fullscreen uses the larger status/cutout inset and reserves the home indicator area', async () => {
  const h = windowHarness();
  h.ability.onWindowStageCreate(h.stage);
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal(h.storage.get('playerTopInsetPx'), 108);
  assert.equal(h.storage.get('playerBottomInsetPx'), 72);
  assert.equal(h.hasListener(), true);
});
test('safe-area changes update insets without adding status/cutout heights together', async () => {
  const h = windowHarness();
  h.ability.onWindowStageCreate(h.stage);
  await new Promise((resolve) => setImmediate(resolve));
  h.areas[0].topRect.height = 120;
  h.areas[2].bottomRect.height = 60;
  h.emitAreaChange(0);
  assert.equal(h.storage.get('playerTopInsetPx'), 120);
  assert.equal(h.storage.get('playerBottomInsetPx'), 60);
  h.ability.onWindowStageDestroy();
  assert.equal(h.hasListener(), false);
});
test('unsupported cutout query does not discard usable status/gesture insets', async () => {
  const h = windowHarness();
  const read = h.mainWindow.getWindowAvoidArea;
  h.mainWindow.getWindowAvoidArea = (type) => {
    if (type === 1) throw new Error('cutout API unavailable');
    return read(type);
  };
  h.ability.onWindowStageCreate(h.stage);
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal(h.storage.get('playerTopInsetPx'), 90);
  assert.equal(h.storage.get('playerBottomInsetPx'), 72);
});
const navigation = load('utils/NavigationUtils');
const headerEnums = {
  ScrollEffectType: { IMMERSIVE_GRADIENT_BLUR: 3 },
  IconStyleMode: { SMALL: 100 }, DividerShowType: { OFF: 0 }, TitleSize: { TITLE_S: 0 },
};
const libraryNavigationStyles = load('theme/LibraryNavigation', {
  '@kit.UIDesignKit': headerEnums,
  '@kit.ArkUI': { LengthMetrics: { vp: (value) => value } },
}, { Color: { Transparent: 'transparent' }, $r: (name) => ({ resource: name }) });

test('native tab order is library, listening, account while existing page IDs remain stable', () => {
  assert.equal(navigation.pageToTabIndex(1), 0);
  assert.equal(navigation.pageToTabIndex(0), 1);
  assert.equal(navigation.pageToTabIndex(2), 2);
  assert.equal(navigation.tabIndexToPage(0), 1);
  assert.equal(navigation.tabIndexToPage(1), 0);
  assert.equal(navigation.tabIndexToPage(2), 2);
});
test('tab/page mapping round-trips for all three navigation destinations', () => {
  for (const page of [0, 1, 2]) {
    assert.equal(navigation.tabIndexToPage(navigation.pageToTabIndex(page)), page);
  }
});
test('invalid navigation indices fall back to the listening page', () => {
  assert.equal(navigation.pageToTabIndex(-1), 1);
  assert.equal(navigation.tabIndexToPage(99), 0);
});

function materialPolicy(supported) {
  return load('services/MaterialPolicy', {
    '@kit.UIDesignKit': { hdsMaterial: {
      MaterialType: { NONE: 0, ADAPTIVE: 100, IMMERSIVE: 101 },
      getSystemMaterialTypes: () => {
        if (supported instanceof Error) throw supported;
        return supported;
      },
    } },
  }).navigationMaterialType();
}
test('request real immersive material when the system policy permits it', () => {
  assert.equal(materialPolicy([100, 101]), 101);
});
test('follow system policy when immersive material is not allowed', () => {
  assert.equal(materialPolicy([100]), 100);
  assert.equal(materialPolicy([0]), 100);
  assert.equal(materialPolicy([]), 100);
});
test('material query failures use an adaptive fallback rather than crashing the UI', () => {
  assert.equal(materialPolicy(new Error('policy query unavailable')), 100);
});
test('returning from system settings refreshes the material policy', () => {
  const h = windowHarness();
  h.ability.onForeground();
  assert.equal(h.storage.get('playerNavigationMaterial'), 101);
});
const themeModule = load('theme/MusicTheme');
const theme = themeModule.darkTheme;
const lightTheme = themeModule.lightTheme;
test('the monochrome brand uses white actions at night and near-black by day', () => {
  const night = themeModule.paletteFor(false);
  const day = themeModule.paletteFor(true);
  assert.equal(night.primary, '#FFFFFF');
  assert.equal(night.accent, '#FFFFFF');
  assert.notEqual(night.primary, night.background, 'actions never disappear into the page');
  assert.equal(day.primary, '#14181C');
  assert.equal(day.accent, '#14181C');
  assert.notEqual(day.primary, day.background, 'actions never disappear into the page');
  // The base palette is untinted; only the runtime cover palette may recolour it.
  assert.equal(night.tinted, false);
  assert.equal(day.tinted, false);
});
test('action labels stay readable on every gradient stop in both themes', () => {
  const luminance = (hex) => {
    const rgb = [1, 3, 5].map((offset) => parseInt(hex.slice(offset, offset + 2), 16) / 255)
      .map((channel) => channel <= 0.04045 ? channel / 12.92 : ((channel + 0.055) / 1.055) ** 2.4);
    return rgb[0] * 0.2126 + rgb[1] * 0.7152 + rgb[2] * 0.0722;
  };
  for (const day of [false, true]) {
    const palette = themeModule.paletteFor(day);
    for (const background of [palette.primary, palette.gradientStart, palette.gradientMiddle, palette.gradientEnd]) {
      const a = luminance(palette.onPrimary);
      const b = luminance(background);
      const ratio = (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05);
      assert.ok(ratio >= 4.5, `${day ? 'day' : 'night'} label contrast on ${background}: ${ratio}`);
    }
  }
});
test('visible action icons share a filled 24px vector canvas', () => {
  const media = path.resolve(root, '../resources/base/media');
  for (const name of ['play', 'pause', 'next', 'previous', 'heart', 'heart_filled', 'library',
    'library_tabs', 'person', 'queue', 'menu', 'more', 'close', 'search', 'music', 'server']) {
    const svg = fs.readFileSync(path.join(media, 'ic_' + name + '.svg'), 'utf8');
    assert.match(svg, /viewBox="0 0 24 24"/, name + ' must use the common canvas');
    assert.match(svg, /fill="#FFFFFF"/, name + ' must use a tintable solid silhouette');
    assert.doesNotMatch(svg, /stroke-width=/, name + ' must not use the old thin outline style');
  }
});

test('the favorite heart state is carried by colour: grey until it takes the artwork accent', () => {
  // One solid tintable glyph for both states, so only the colour changes.
  const media = path.resolve(root, '../resources/base/media');
  assert.equal(fs.readFileSync(path.join(media, 'ic_heart.svg'), 'utf8'),
    fs.readFileSync(path.join(media, 'ic_heart_filled.svg'), 'utf8'));
  const page = fs.readFileSync(path.join(root, 'components/PlayerSongPage.ets'), 'utf8');
  assert.match(page, /this\.favorite \? this\.colors\.tintAccent : this\.colors\.textMuted/);
  for (const day of [false, true]) {
    const base = coverTheme.paletteFor(day);
    assert.notEqual(base.tintAccent, base.textMuted, 'inactive and active hearts must differ in the base theme');
    const tinted = cover.appPalette(base, cover.shadesFor(new cover.RgbColor(200, 40, 50), day), day);
    assert.notEqual(tinted.tintAccent, tinted.textMuted, 'inactive and active hearts must differ over artwork');
    assert.ok(cover.contrastRatio(cover.hexToRgb(tinted.tintAccent), cover.hexToRgb(tinted.background)) >= 4.5,
      `${day ? 'day' : 'night'} favorited heart is readable on the page`);
    const hue = cover.rgbToHsl(cover.hexToRgb(tinted.tintAccent)).h;
    assert.ok(hue < 20 || hue > 340, 'the artwork hue is preserved instead of washing out to grey');
    // A neutral artwork must not invent a hue: the monochrome accent stays.
    const neutral = cover.appPalette(base, cover.shadesFor(new cover.RgbColor(128, 128, 128), day), day);
    assert.equal(neutral.tintAccent, neutral.accent);
  }
});

test('AMOLED dark theme stays true black and the day theme turns the page white', () => {
  assert.equal(theme.background, '#000000');
  assert.equal(lightTheme.background, '#FFFFFF');
  assert.equal(theme.textPrimary, '#FFFFFF');
  assert.equal(lightTheme.textPrimary, '#16191C');
  const source = fs.readFileSync(path.join(root, 'pages/Index.ets'), 'utf8');
  assert.ok(source.includes('.backgroundColor(this.palette.background)'));
  assert.ok(source.includes('backgroundColor: this.palette.background'));
  assert.ok(source.includes('setThemeMode(context, mode'));
  for (const mode of ['base', 'dark']) {
    const file = path.resolve(root, '../resources', mode, 'element/color.json');
    const colors = JSON.parse(fs.readFileSync(file, 'utf8'));
    assert.equal(colors.color.find((color) => color.name === 'start_window_background').value, '#000000');
  }
  const light = path.resolve(root, '../resources/light/element/color.json');
  const lightColors = JSON.parse(fs.readFileSync(light, 'utf8'));
  assert.equal(lightColors.color.find((color) => color.name === 'start_window_background').value, '#FFFFFF');
});

function appThemeHarness() {
  const storage = new Map();
  const bars = [];
  const calls = [];
  const appTheme = load('services/AppTheme', {
    '@kit.AbilityKit': { ConfigurationConstant: { ColorMode: { COLOR_MODE_LIGHT: 1, COLOR_MODE_DARK: 0 } } },
    '@kit.ArkUI': { window: { async getLastWindow() {
      return { async setWindowSystemBarProperties(value) { bars.push(value); } };
    } } },
  }, {
    AppStorage: { setOrCreate(key, value) { storage.set(key, value); }, get(key) { return storage.get(key); } },
  });
  const context = { getApplicationContext() { return { setColorMode(mode) { calls.push(mode); } }; } };
  return { appTheme, storage, bars, calls, context };
}
test('day mode publishes a white palette and keeps native color mode and system bars in sync', async () => {
  const h = appThemeHarness();
  const palette = h.appTheme.setDayMode(h.context, true);
  assert.equal(palette.background, '#FFFFFF');
  assert.equal(h.storage.get('dayMode'), true);
  assert.equal(h.storage.get('palette').background, '#FFFFFF');
  assert.deepEqual(h.calls, [1]);
  await h.appTheme.applySystemBars(h.context, true);
  assert.equal(h.bars[0].statusBarContentColor, '#000000');
  const night = h.appTheme.setDayMode(h.context, false);
  assert.equal(night.background, '#000000');
  assert.equal(h.storage.get('dayMode'), false);
  assert.deepEqual(h.calls, [1, 0]);
  await h.appTheme.applySystemBars(h.context, false);
  assert.equal(h.bars[1].navigationBarContentColor, '#FFFFFF');
});
test('day and night text colors keep readable contrast on their page backgrounds', () => {
  const luminance = (hex) => {
    const rgb = [1, 3, 5].map((offset) => parseInt(hex.slice(offset, offset + 2), 16) / 255)
      .map((channel) => channel <= 0.04045 ? channel / 12.92 : ((channel + 0.055) / 1.055) ** 2.4);
    return rgb[0] * 0.2126 + rgb[1] * 0.7152 + rgb[2] * 0.0722;
  };
  for (const palette of [theme, lightTheme]) {
    for (const [foreground, background] of [[palette.textPrimary, palette.background],
      [palette.textSecondary, palette.background], [palette.textTertiary, palette.background],
      [palette.accent, palette.background]]) {
      const a = luminance(foreground); const b = luminance(background);
      const ratio = (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05);
      assert.ok(ratio >= 3, `contrast ${foreground} on ${background}: ${ratio}`);
    }
  }
});
test('settings exposes a persisted day/night switch restored before the first frame', () => {
  const page = fs.readFileSync(path.join(root, 'pages/Index.ets'), 'utf8');
  assert.match(page, /id\('theme-mode-selector'\)/);
  assert.ok(page.includes('setThemePreference('));
  assert.ok(page.includes('THEME_MODE_PREFERENCE_KEY'));
  assert.ok(page.includes('DAY_MODE_PREFERENCE_KEY'));
  const ability = fs.readFileSync(path.join(root, 'entryability/EntryAbility.ets'), 'utf8');
  assert.ok(ability.includes('restoreTheme'));
  assert.ok(ability.includes('THEME_MODE_PREFERENCE_KEY'));
  assert.ok(ability.includes('DAY_MODE_PREFERENCE_KEY'));
  assert.ok(ability.includes('onConfigurationUpdate'));
});
test('day/night switch recreates the native HDS tab bar so its colors update', () => {
  const page = fs.readFileSync(path.join(root, 'pages/Index.ets'), 'utf8');
  assert.match(page, /if \(this\.dayMode\) \{\s*this\.mainTabs\(\)\s*\} else \{\s*this\.mainTabs\(\)\s*\}/);
  assert.ok(page.includes('unselectedColor: this.palette.navUnselected'));
});
test('tintable icons use solid fills instead of untintable strokes', () => {
  const media = path.resolve(root, '../resources/base/media');
  for (const name of ['chevron_left', 'chevron_right', 'repeat']) {
    const svg = fs.readFileSync(path.join(media, 'ic_' + name + '.svg'), 'utf8');
    assert.match(svg, /fill="#FFFFFF"/, name + ' must be a tintable solid silhouette');
    assert.doesNotMatch(svg, /stroke="#/, name + ' must not rely on a hardcoded stroke color');
  }
});
test('only the listening tab restores the header while other pages stay raised', () => {
  const source = fs.readFileSync(path.join(root, 'pages/Index.ets'), 'utf8');
  const build = source.slice(source.indexOf('  private mainTabs()'));
  assert.equal((build.match(/this\.playerHeader\(\)/g) || []).length, 1);
  assert.match(build, /Column\(\) \{\s*this\.playerHeader\(\)\s*this\.playerPage\(\)/);
  for (const page of ['libraryPage', 'myPage']) {
    const index = build.indexOf('this.' + page + '()');
    const content = build.slice(build.lastIndexOf('TabContent()', index), build.indexOf('}.tabBar', index));
    assert.ok(index >= 0);
    assert.ok(!content.includes('playerHeader'));
  }
  assert.ok(source.includes('.borderRadius(14).clip(true).margin({ top: 24 })') ||
    fs.readFileSync(path.join(root, 'components/PlayerSongPage.ets'), 'utf8')
      .includes('CoverArt({ source: this.cover, edge: this.coverEdge, radius: 14 })'));
  assert.ok(source.includes('top: this.getUIContext().px2vp(this.topInsetPx)'));
});
function subsonicOK(data = {}) {
  return { responseCode: 200, result: JSON.stringify({ 'subsonic-response': { status: 'ok', ...data } }) };
}
test('home shelves request server album lists with correct kinds and paging', async () => {
  const h = navHarness([undefined, subsonicOK({ albumList2: { album: [
    { id: 'album&1', name: 'Paragon', artist: 'Test Artist', coverArt: 'cover&1', duration: 267, songCount: 6, year: 2013 },
  ] } }), subsonicOK(), subsonicOK()]);
  await h.client.connect('https://music.example.com/navidrome', 'listener', 'password');
  const albums = await h.client.albums('recent', 24, 24);
  assert.equal(h.requests[1].pathname, '/navidrome/rest/getAlbumList2.view');
  assert.equal(h.requests[1].searchParams.get('type'), 'recent');
  assert.equal(h.requests[1].searchParams.get('offset'), '24');
  assert.equal(h.requests[1].searchParams.get('size'), '24');
  assert.equal(albums[0].duration, 267000);
  assert.equal(albums[0].year, 2013);
  assert.equal(albums[0].songCount, 6);
  assert.equal(new URL(albums[0].cover).searchParams.get('id'), 'cover&1');
  await h.client.albums('frequent');
  await h.client.albums('newest');
  assert.equal(h.requests[2].searchParams.get('type'), 'frequent');
  assert.equal(h.requests[3].searchParams.get('type'), 'newest');
});
test('album detail and featured tracks are real server songs with stream URLs', async () => {
  const h = navHarness([undefined,
    subsonicOK({ album: { id: 'album1', song: [{ id: 'track1', title: 'Track', albumId: 'album1', duration: 42 }] } }),
    subsonicOK({ randomSongs: { song: [{ id: 'track2', title: 'Featured', duration: 100 }] } }),
  ]);
  await h.client.connect('https://music.example.com', 'listener', 'password');
  const songs = await h.client.albumTracks('album&1');
  assert.equal(h.requests[1].searchParams.get('id'), 'album&1');
  assert.equal(songs[0].remoteId, 'track1');
  assert.equal(songs[0].albumId, 'album1');
  assert.equal(new URL(songs[0].uri).pathname, '/rest/stream.view');
  assert.equal((await h.client.randomSongs())[0].title, 'Featured');
  assert.equal(h.requests[2].searchParams.get('size'), '10');
});
test('saved token sessions restore without requiring plaintext password', async () => {
  const h = navHarness([subsonicOK({ type: 'navidrome', serverVersion: 'test', version: '1.16.1' })]);
  await h.client.restore({ url: 'https://music.example.com/', username: 'saved-user', token: 'a'.repeat(32), salt: 'b'.repeat(32), protocol: '1.16.1' });
  assert.equal(h.requests[0].searchParams.get('t'), 'a'.repeat(32));
  assert.equal(h.requests[0].searchParams.get('s'), 'b'.repeat(32));
  assert.equal(h.client.serverInfo().name, 'navidrome');
  const session = h.client.credentials();
  assert.deepEqual(Object.keys(session).sort(), ['protocol', 'salt', 'token', 'url', 'username']);
  session.url = 'https://unrelated.example.com';
  assert.equal(h.client.credentials().url, 'https://music.example.com');
});
test('invalid saved credentials are rejected before making a request', async () => {
  const h = navHarness([]);
  await assert.rejects(h.client.restore({ url: 'https://music.example.com', username: 'user', token: 'bad', salt: 'bad', protocol: '1.16.1' }));
  assert.equal(h.requests.length, 0);
});
test('version negotiation retries once with the server protocol', async () => {
  const h = navHarness([
    { responseCode: 200, result: JSON.stringify({ 'subsonic-response': { status: 'failed', version: '1.15.0', error: { code: 30 } } }) },
    subsonicOK({ version: '1.15.0' }),
  ]);
  await h.client.connect('https://music.example.com', 'user', 'pass');
  assert.equal(h.requests.length, 2);
  assert.equal(h.requests[1].searchParams.get('v'), '1.15.0');
  assert.equal(h.client.credentials().protocol, '1.15.0');
  assert.equal(h.destroyed(), 2);
});
test('request errors do not expose authentication tokens or response HTML', async () => {
  for (const response of [new Error('GET https://music.example.com/?t=VERY_SECRET'),
    { responseCode: 200, result: '<html>VERY_SECRET</html>' },
    { responseCode: 200, result: '{"subsonic-response":{"status":"failed","error":{"code":40,"message":"VERY_SECRET"}}}' },
  ]) {
    const h = navHarness([response]);
    await assert.rejects(h.client.connect('https://music.example.com', 'user', 'pass'), (error) => {
      assert.equal(error.message.includes('VERY_SECRET'), false);
      assert.equal(error.message.includes('t='), false);
      return true;
    });
    assert.equal(h.destroyed(), 1);
  }
});
test('account identities isolate remote item IDs on the same server', async () => {
  const response = subsonicOK({ searchResult3: { song: [{ id: 'same-song', title: 'Song' }] } });
  const first = navHarness([undefined, response]);
  const second = navHarness([undefined, response]);
  await first.client.connect('https://music.example.com', 'account-one', 'pass');
  await second.client.connect('https://music.example.com', 'account-two', 'pass');
  const a = (await first.client.songs())[0];
  const b = (await second.client.songs())[0];
  assert.notEqual(a.id, b.id);
});
test('scrobble separates now-playing and submitted plays for Navidrome tracks only', async () => {
  const h = navHarness([]);
  await h.client.connect('https://music.example.com', 'user', 'pass');
  await h.client.scrobble({ remoteId: '' }, false);
  assert.equal(h.requests.length, 1);
  await h.client.scrobble({ remoteId: 'track&1' }, false);
  await h.client.scrobble({ remoteId: 'track&1' }, true);
  assert.equal(h.requests[1].searchParams.get('submission'), 'false');
  assert.equal(h.requests[2].searchParams.get('submission'), 'true');
  assert.equal(h.requests[1].searchParams.get('id'), 'track&1');
});

test('credential expiry is reported, but resource permission errors do not expire the account', async () => {
  const h = navHarness([undefined,
    { responseCode: 200, result: '{"subsonic-response":{"status":"failed","error":{"code":40}}}' },
    { responseCode: 403, result: '' },
  ]);
  await h.client.connect('https://music.example.com', 'user', 'pass');
  let expired = 0;
  h.client.onUnauthorized = () => expired++;
  await assert.rejects(h.client.songs());
  assert.equal(expired, 1);
  await assert.rejects(h.client.albums('newest'));
  assert.equal(expired, 1);
});
test('login address validation rejects unsupported schemes and defaults scheme-less hosts to HTTPS', async () => {
  const h = navHarness([]);
  await assert.rejects(h.client.connect('ftp://music.example.com', 'user', 'pass'), (error) => {
    assert.ok(error.message.includes('http://'));
    return true;
  });
  assert.equal(h.requests.length, 0);

  await h.client.connect('music.example.com', 'user', 'pass');
  assert.equal(h.requests.length, 1);
  assert.equal(h.requests[0].origin, 'https://music.example.com');
});
test('HTTP contract integration: token login, rejected password, albums and album playback queue', async () => {
  const nodeHttp = require('node:http');
  const seen = [];
  const server = nodeHttp.createServer((req, res) => {
    const url = new URL(req.url, 'http://localhost');
    seen.push(url.pathname);
    const token = crypto.createHash('md5').update('test-password' + url.searchParams.get('s')).digest('hex');
    let response;
    if (url.searchParams.get('u') !== 'test-user' || url.searchParams.get('t') !== token) {
      response = { status: 'failed', error: { code: 40 } };
    } else {
      const method = url.pathname.split('/').at(-1);
      response = { status: 'ok', version: '1.16.1', type: 'navidrome', serverVersion: 'contract-test' };
      if (method === 'getAlbumList2.view') response.albumList2 = { album: [{ id: 'a1', name: 'Test Album', songCount: 1 }] };
      if (method === 'getAlbum.view') response.album = { id: 'a1', song: [{ id: 's1', title: 'Test Song', albumId: 'a1', duration: 120 }] };
    }
    res.writeHead(200, { 'content-type': 'application/json' });
    res.end(JSON.stringify({ 'subsonic-response': response }));
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const base = `http://127.0.0.1:${server.address().port}/navi`;
  const transport = async (url) => {
    const result = await fetch(url);
    return { responseCode: result.status, result: await result.text() };
  };
  try {
    const rejected = navHarness([], transport);
    await assert.rejects(rejected.client.connect(base, 'test-user', 'wrong-password'));
    const h = navHarness([], transport);
    await h.client.connect(base, 'test-user', 'test-password');
    assert.equal(h.client.serverInfo().name, 'navidrome');
    const albums = await h.client.albums('newest');
    const queue = await h.client.albumTracks(albums[0].remoteId);
    assert.equal(queue.length, 1);
    assert.equal(queue[0].title, 'Test Song');
    assert.equal(new URL(queue[0].uri).pathname, '/navi/rest/stream.view');
    assert.ok(seen.includes('/navi/rest/getAlbumList2.view'));
    assert.ok(seen.includes('/navi/rest/getAlbum.view'));
  } finally {
    server.closeAllConnections();
    await new Promise((resolve) => server.close(resolve));
  }
});
const mediaInputMock = {
  Action: { CANCEL: 0, DOWN: 1, UP: 2 },
  KeyCode: { KEYCODE_MEDIA_PLAY_PAUSE: 10, KEYCODE_MEDIA_STOP: 11, KEYCODE_MEDIA_NEXT: 12, KEYCODE_MEDIA_PREVIOUS: 13,
    KEYCODE_MEDIA_PLAY: 2085, KEYCODE_MEDIA_PAUSE: 2086, KEYCODE_PLAYPAUSE: 2630 },
};
function fakePixelMap(name) { return { name, released: 0, async release() { this.released++; } }; }
function backgroundHarness(options = {}) {
  const placeholder = fakePixelMap('placeholder'); const artworkLoads = [];
  class Artwork {
    async placeholder() { return placeholder; }
    cancel() {}
    async load(track) { artworkLoads.push(track.id); return options.loadArtwork ? await options.loadArtwork(track) : undefined; }
  }
  const calls = [];
  const metadata = [];
  const playbackStates = [];
  const mediaHandlers = {};
  let cancel;
  let sessionCount = 0;
  let starts = 0;
  let stops = 0;
  let destroys = 0;
  const session = {
    on(name, callback) { mediaHandlers[name] = callback; },
    async setBackgroundPlayMode(mode) { assert.equal(mode, 0); },
    async setLaunchAbility() { calls.push('launch'); if (options.failLaunch) throw Object.assign(new Error('failed'), { code: 6600102 }); },
    async setAVMetadata(value) { if (options.setMetadata) await options.setMetadata(value); metadata.push(value); calls.push('metadata'); },
    async activate() { calls.push('activate'); },
    async deactivate() { calls.push('deactivate'); },
    async destroy() { destroys++; },
    async setAVPlaybackState(value) { if (options.setPlaybackState) await options.setPlaybackState(value); if (options.failState) throw new Error('metadata service unavailable'); playbackStates.push(value); },
  };
  const commands = [];
  const { BackgroundAudioSession } = load('services/BackgroundAudioSession', {
    './MediaArtwork': { MediaArtwork: Artwork }, '@kit.InputKit': mediaInputMock,
    '@kit.AbilityKit': { wantAgent: {
      OperationType: { START_ABILITY: 1 }, WantAgentFlags: { UPDATE_PRESENT_FLAG: 3 },
      async getWantAgent(options) { assert.equal(options.wants[0].bundleName, 'com.nightjar.player'); return {}; },
    } },
    '@kit.BackgroundTasksKit': { backgroundTaskManager: {
      BackgroundMode: { AUDIO_PLAYBACK: 2 },
      on(name, callback) { if (name === 'continuousTaskCancel') cancel = callback; },
      off() { cancel = undefined; },
      async startBackgroundRunning(context, mode) {
        assert.equal(mode, 2);
        if (options.failStart) throw Object.assign(new Error('denied'), { code: 9800006 });
        starts++; calls.push('background-start');
      },
      async stopBackgroundRunning() { stops++; if (options.cancelOnStop) cancel?.({ reason: 0 }); },
    } },
    '@kit.AVSessionKit': { avSession: {
      async createAVSession(context, tag, type) { assert.equal(type, 'audio'); sessionCount++; return session; },
      LoopMode: { LOOP_MODE_LIST: 2, LOOP_MODE_SINGLE: 1, LOOP_MODE_SHUFFLE: 3 },
      PlaybackState: { PLAYBACK_STATE_PLAY: 2, PLAYBACK_STATE_PAUSE: 3, PLAYBACK_STATE_STOP: 6, PLAYBACK_STATE_BUFFERING: 11 },
      BackgroundPlayMode: { ENABLE_BACKGROUND_PLAY: 0 },
    } },
    '@kit.PerformanceAnalysisKit': { hilog: { info() {}, warn() {}, error() {} } },
  });
  const support = new BackgroundAudioSession({
    play: () => commands.push('play'), pause: () => commands.push('pause'), toggle: () => commands.push('toggle'), next: () => commands.push('next'),
    previous: () => commands.push('previous'), seek: (position) => commands.push(['seek', position]),
    stop: () => commands.push('stop'), cycleMode: () => commands.push('cycleMode'),
  });
  if (!options.skipConfigure) support.configure({ abilityInfo: { bundleName: 'com.nightjar.player', name: 'EntryAbility' } });
  return { support, calls, metadata, playbackStates, mediaHandlers, commands, SessionClass: BackgroundAudioSession, placeholder, artworkLoads,
    starts: () => starts, stops: () => stops, sessionCount: () => sessionCount, destroys: () => destroys,
    cancel: () => cancel?.({ reason: 1 }), hasCancelListener: () => !!cancel };
}
const backgroundTrack = () => ({ ...track('background'), title: 'Title', artist: 'Artist', album: 'Album', cover: 'https://music.example.com/art?t=SECRET' });
test('audio task initializes AVSession and metadata before requesting keep-alive', async () => {
  const h = backgroundHarness();
  await h.support.begin(backgroundTrack());
  await h.support.begin(backgroundTrack());
  assert.equal(h.sessionCount(), 1);
  assert.equal(h.starts(), 1);
  assert.ok(h.calls.indexOf('metadata') < h.calls.indexOf('background-start'));
  assert.ok(h.calls.indexOf('activate') < h.calls.indexOf('background-start'));
  assert.equal(JSON.stringify(h.metadata).includes('SECRET'), false);
  assert.equal(h.metadata[0].assetId, 'nightjar-1');
  await h.support.destroy();
});
test('pause relinquishes the background task and resume reacquires it without destroying media controls', async () => {
  const h = backgroundHarness({ cancelOnStop: true });
  let cancelled = 0;
  h.support.onCancelled = () => cancelled++;
  await h.support.begin(backgroundTrack());
  h.support.update(backgroundTrack(), { playing: false, loading: false, position: 5000, duration: 180000 }, 0);
  await h.support.flush();
  assert.equal(h.stops(), 1);
  assert.equal(cancelled, 0);
  assert.equal(h.destroys(), 0);
  await h.support.begin(backgroundTrack());
  assert.equal(h.starts(), 2);
  await h.support.destroy();
  assert.equal(h.hasCancelListener(), false);
});
test('media session controls dispatch explicit play/pause/next/previous/seek/stop actions', async () => {
  const h = backgroundHarness();
  await h.support.begin(backgroundTrack());
  h.mediaHandlers.play(); h.mediaHandlers.pause(); h.mediaHandlers.playNext(); h.mediaHandlers.playPrevious();
  // Two taps with different reported icons must both advance the app cycle:
  // the controller sends its current state, not a requested mode.
  h.mediaHandlers.seek(9000); h.mediaHandlers.setLoopMode(1); h.mediaHandlers.setLoopMode(3); h.mediaHandlers.stop();
  assert.deepEqual(h.commands, ['play', 'pause', 'next', 'previous', ['seek', 9000], 'cycleMode', 'cycleMode', 'stop']);
  await h.support.destroy();
});
test('system task cancellation pauses rather than silently claiming keep-alive is still active', async () => {
  const h = backgroundHarness(); let cancelled = 0;
  h.support.onCancelled = () => cancelled++;
  await h.support.begin(backgroundTrack()); h.cancel();
  assert.equal(cancelled, 1);
  await h.support.begin(backgroundTrack());
  assert.equal(h.starts(), 2);
  await h.support.destroy();
});
test('background task permission failures are actionable and failed session setup is cleaned up', async () => {
  const denied = backgroundHarness({ failStart: true });
  await assert.rejects(denied.support.begin(backgroundTrack()), (error) => error.message.includes('9800006'));
  assert.equal(denied.starts(), 0);
  await denied.support.destroy();
  const broken = backgroundHarness({ failLaunch: true });
  await assert.rejects(broken.support.begin(backgroundTrack()));
  assert.equal(broken.destroys(), 1);
  await broken.support.destroy();
});
function runtimeHarness(options = {}) {
  const engines = [];
  const supports = [];
  const settings = options.settings || new Map();
  class Engine {
    constructor() { engines.push(this); this.releases = 0; this.pauses = 0; this.current = undefined; this.bufferedAhead = undefined; }
    invalidate() {}
    hasPlayer() { return !!this.current; }
    async play(track, position = 0) {
      this.current = track;
      this.position = position;
      this.bufferedAhead = undefined;
      this.onChange({ playing: false, loading: true, position, duration: track.duration, bufferedAhead: undefined, buffering: false });
      await this.beforePlay();
      if (this.canPlay()) this.onChange({ playing: true, loading: false, position, duration: track.duration, bufferedAhead: undefined, buffering: false });
    }
    async pause() { this.pauses++; this.onChange({ playing: false, loading: false, position: this.position || 0,
      duration: this.current?.duration || 0, bufferedAhead: this.bufferedAhead, buffering: false }); }
    async resume() { await this.beforePlay(); if (this.canPlay()) this.onChange({ playing: true, loading: false, position: 0,
      duration: this.current.duration, bufferedAhead: this.bufferedAhead, buffering: false }); }
    buffer(ahead) { this.bufferedAhead = ahead; this.onChange({ playing: true, loading: false, position: this.position || 0,
      duration: this.current.duration, bufferedAhead: ahead, buffering: false }); }
    async release() { this.releases++; }
    seek(value) { this.seekValue = value; }
    time(value) { this.position = value; this.onChange({ playing: true, loading: false, position: value, duration: this.current.duration,
      bufferedAhead: this.bufferedAhead, buffering: false }); }
    fail(message = 'decoder error') { if (this.onError) this.onError(message); }
    complete() { this.onChange({ playing: false, loading: false, completed: true, position: this.current.duration, duration: this.current.duration }); this.onCompleted(); }
  }
  class Support {
    constructor(commands) { supports.push(this); this.commands = commands; this.stops = 0; this.updates = []; this.begins = []; }
    configure() {}
    async begin(track) { this.begins.push(track.id); }
    update(track, state) { this.updates.push({ track: track?.id, ...state }); }
    async stop() { this.stops++; }
    async destroy() { this.destroyed = true; }
    async flush() {}
  }
  const ActualSupport = options.SupportClass ? class extends options.SupportClass { constructor(commands) { super(commands); supports.push(this); } } : Support;
  const { PlaybackRuntime } = load('services/PlaybackRuntime', {
    './MusicPlayer': { MusicPlayer: Engine }, './BackgroundAudioSession': { BackgroundAudioSession: ActualSupport },
    './LibraryStore': { LibraryStore: class {
      read(key, fallback) { return settings.get(key) ?? fallback; }
      async write(key, value) { settings.set(key, value); }
    } },
    '@kit.AbilityKit': {}, '@kit.PerformanceAnalysisKit': { hilog: { info() {}, warn() {}, error() {} } },
  });
  const runtime = new PlaybackRuntime();
  const context = { abilityInfo: { bundleName: 'com.nightjar.player', name: 'EntryAbility' }, moved: 0,
    async moveAbilityToBackground() { this.moved++; } };
  runtime.configure(context);
  return { runtime, engine: engines.at(-1), support: supports.at(-1), context, settings };
}
test('UI detach and Home/background transitions do not pause or release audio', async () => {
  const h = runtimeHarness(); let updates = 0;
  const detach = h.runtime.subscribe(() => updates++);
  await h.runtime.play(track('a'), [track('a')]);
  detach(); const before = updates;
  h.runtime.setForeground(false);
  h.engine.time(12345);
  assert.equal(updates, before);
  assert.equal(h.engine.releases, 0);
  assert.equal(h.engine.pauses, 0);
  assert.equal(h.runtime.snapshot().state.position, 12345);
  assert.equal(h.runtime.snapshot().state.playing, true);
  const snapshots = [];
  const close = h.runtime.subscribe((snapshot) => snapshots.push(snapshot));
  assert.equal(snapshots[0].current.id, 'a');
  assert.equal(snapshots[0].state.position, 12345);
  close(); await h.runtime.shutdown();
});
test('background queue completion advances without a paused-state/task-stop gap', async () => {
  const h = runtimeHarness();
  await h.runtime.play(track('a'), [track('a'), track('b')]);
  h.runtime.setForeground(false);
  h.engine.complete();
  await h.runtime.flush();
  assert.equal(h.runtime.snapshot().current.id, 'b');
  assert.equal(h.runtime.snapshot().state.playing, true);
  assert.equal(h.support.stops, 0);
  assert.equal(h.support.updates.some((state) => !state.playing && !state.loading), false);
  await h.runtime.shutdown();
});
test('system media controls resume idempotently and single-repeat works without a page', async () => {
  const h = runtimeHarness();
  await h.runtime.play(track('a'), [track('a'), track('b')]);
  h.support.commands.pause(); await h.runtime.flush();
  assert.equal(h.runtime.snapshot().state.playing, false);
  h.support.commands.play(); await h.runtime.flush();
  h.support.commands.play(); await h.runtime.flush();
  assert.equal(h.runtime.snapshot().state.playing, true);
  h.support.commands.cycleMode();
  assert.equal(h.runtime.snapshot().mode, 1);
  h.engine.complete(); await h.runtime.flush();
  assert.equal(h.runtime.snapshot().current.id, 'a');
  h.support.commands.seek(12000); assert.equal(h.engine.seekValue, 12000);
  await h.runtime.shutdown();
});
test('only explicit stop or Ability destruction releases the runtime and background support', async () => {
  const h = runtimeHarness(); await h.runtime.play(track('a'), [track('a')]);
  await h.runtime.moveToBackground();
  assert.equal(h.context.moved, 1);
  assert.equal(h.engine.releases, 0);
  await h.runtime.stop();
  assert.equal(h.engine.releases, 1);
  assert.equal(h.runtime.snapshot().current, undefined);
  await h.runtime.shutdown();
  assert.equal(h.support.destroyed, true);
});
test('UI recreation cannot duplicate history/scrobble claims for an already-playing track', async () => {
  const h = runtimeHarness(); await h.runtime.play(track('a'), [track('a')]);
  const seq = h.runtime.snapshot().sequence;
  assert.equal(h.runtime.claimPlaybackStart(seq), true);
  assert.equal(h.runtime.claimPlaybackStart(seq), false);
  assert.equal(h.runtime.claimScrobble(seq), true);
  assert.equal(h.runtime.claimScrobble(seq), false);
  h.runtime.skip(1, true); await h.runtime.flush();
  assert.equal(h.runtime.claimPlaybackStart(h.runtime.snapshot().sequence), true);
  await h.runtime.shutdown();
});
test('background keep-alive is not used to keep a user-paused stream playing', async () => {
  const h = playerHarness(); let ready;
  h.engine.beforePlay = () => new Promise((resolve) => { ready = resolve; });
  await h.engine.play(track('a'));
  const initialized = h.players[0].emit('initialized');
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal(h.players[0].state, 'prepared');
  await h.engine.pause();
  ready(); await initialized;
  assert.notEqual(h.players[0].state, 'playing');
  await h.engine.release();
});
test('Ability background/window destruction do not shut down the player; Ability destruction does', () => {
  const h = windowHarness();
  h.ability.onBackground(); h.ability.onWindowStageDestroy();
  assert.ok(h.calls.some((call) => call[0] === 'playback-foreground' && call[1] === false));
  assert.equal(h.calls.some((call) => call[0] === 'playback-shutdown'), false);
  h.ability.onDestroy();
  assert.equal(h.calls.filter((call) => call[0] === 'playback-shutdown').length, 1);
});
test('manifest declares background audio and page teardown only unsubscribes', () => {
  const profile = fs.readFileSync(path.resolve(root, '../module.json5'), 'utf8');
  assert.ok(profile.includes('ohos.permission.KEEP_BACKGROUND_RUNNING'));
  assert.match(profile, /"backgroundModes":\s*\["audioPlayback"\]/);
  const page = fs.readFileSync(path.join(root, 'pages/Index.ets'), 'utf8');
  const teardown = page.slice(page.indexOf('  aboutToDisappear()'), page.indexOf('  onBackPress()'));
  assert.doesNotMatch(teardown, /player\.(release|stop|pause)/);
  assert.ok(teardown.includes('unsubscribePlayback'));
  assert.ok(page.includes('this.player.moveToBackground()'));
});

test('pause still stops its background task when updating the media card fails', async () => {
  const h = backgroundHarness({ failState: true });
  await h.support.begin(backgroundTrack());
  h.support.update(backgroundTrack(), { playing: false, loading: false, position: 0, duration: 180000 }, 0);
  await h.support.flush();
  assert.equal(h.stops(), 1);
  await h.support.destroy();
});
test('a pause at the end of a track cannot auto-start the next queued song', async () => {
  const h = runtimeHarness();
  await h.runtime.play(track('a'), [track('a'), track('b')]);
  const paused = h.runtime.pause();
  h.engine.complete();
  await paused; await h.runtime.flush();
  assert.equal(h.runtime.snapshot().current.id, 'a');
  assert.equal(h.runtime.snapshot().state.playing, false);
  await h.runtime.shutdown();
});
test('Ability creation passes its UIAbility context to the shared audio runtime', () => {
  const h = windowHarness();
  h.ability.onCreate({}, {});
  assert.equal(h.calls.filter((call) => call[0] === 'playback-configure').length, 1);
});

test('home data cache avoids repeat calls for tab return and deduplicates concurrent requests', async () => {
  const h = navHarness([undefined, subsonicOK({ albumList2: { album: [{ id: 'cached', name: 'Cached' }] } }), subsonicOK({ randomSongs: { song: [{ id: 'hero', title: 'Hero' }] } })]);
  await h.client.connect('https://music.example.com', 'listener', 'password');
  const [first, second] = await Promise.all([h.client.albums('recent'), h.client.albums('recent')]);
  assert.equal(first[0].title, 'Cached');
  assert.equal(second[0].title, 'Cached');
  await h.client.albums('recent');
  await h.client.randomSongs();
  await h.client.randomSongs();
  assert.equal(h.requests.length, 3); // ping + one album list + one carousel request
});


test('library native navigation keeps its home visible with an empty route stack', () => {
  const source = fs.readFileSync(path.join(root, 'components/LibraryHome.ets'), 'utf8');
  const build = source.slice(source.lastIndexOf('  build() {')).replace(/\/\/[^\r\n]*/g, '');
  // Navigation's NavBar is the entire root page, not merely a title or tab bar.
  assert.doesNotMatch(build, /\.hideNavBar\(true\)/);
  assert.match(build, /Navigation\(this\.pageStack\)\s*\{\s*Column\(\)\s*\{\s*this\.home\(\)/);
  assert.doesNotMatch(build, /\.hideTitleBar\(true\)/);
  assert.match(build, /\.titleBar\(/);
  assert.match(source, /NavDestination\(\)\s*\{\s*this\.albumDetail\(\)/);
  assert.match(source, /NavDestination\(\)\s*\{\s*this\.morePage\(\)/);
});

test('library uses Navidrome as its sole source and has no local-library branches', () => {
  const page = fs.readFileSync(path.join(root, 'pages/Index.ets'), 'utf8');
  const home = fs.readFileSync(path.join(root, 'components/LibraryHome.ets'), 'utf8');
  assert.doesNotMatch(page, /localTracks|importLocal|importing|sourceChip|onOriginChange/);
  assert.doesNotMatch(home, /localTracks|onImport|rankLocalAlbums|导入音乐|添加音乐/);
  assert.match(page, /filterLibraryTracks\(this\.remoteTracks/);
  assert.match(home, /this\.connected \? await this\.loadAlbums/);
  assert.doesNotMatch(home, /this\.local\(/);
});

test('all songs is a native destination in the existing library stack, not a replacement home', () => {
  const page = fs.readFileSync(path.join(root, 'pages/Index.ets'), 'utf8');
  const home = fs.readFileSync(path.join(root, 'components/LibraryHome.ets'), 'utf8');
  assert.doesNotMatch(page, /librarySongsVisible|setSongsVisible/);
  assert.match(page, /pageStack:\s*this\.libraryNavigation/);
  assert.match(page, /songsContent:\s*\(\):\s*void\s*=>\s*\{\s*this\.allSongsPage\(\)/);
  assert.match(page, /this\.libraryNavigation\.pushPathByName\('all-songs',/);
  assert.match(home, /name === 'all-songs'\)\s*\{\s*HdsNavDestination\(\)\s*\{\s*this\.songsContent\(\)/);
  assert.equal((home.match(/Navigation\(this\.pageStack\)/g) || []).length, 1);
  assert.doesNotMatch(page, /Navigation\(this\.libraryNavigation\)/);
});

test('center tab from library or account never toggles after native Tabs selects the player first', () => {
  for (const origin of [1, 2]) {
    const intent = new navigation.PlaybackTabIntent();
    intent.beginGesture(origin);
    intent.beforePageChange(origin, 0);
    assert.equal(intent.shouldToggle(0), false);
    intent.beginGesture(0);
    assert.equal(intent.shouldToggle(0), true);
  }
});

test('center tab click before native selection only navigates and does not block the next player tap', () => {
  const intent = new navigation.PlaybackTabIntent();
  intent.beginGesture(1);
  assert.equal(intent.shouldToggle(1), false);
  intent.beforePageChange(1, 0);
  intent.beginGesture(0);
  assert.equal(intent.shouldToggle(0), true);
});

test('center tab reselect on the player toggles, but a cancelled touch does not', () => {
  const intent = new navigation.PlaybackTabIntent();
  intent.beginGesture(0);
  intent.beforePageChange(0, 0);
  assert.equal(intent.shouldToggle(0), true);
  intent.beginGesture(0);
  intent.cancelGesture();
  assert.equal(intent.shouldToggle(0), false);
});

test('center tab non-touch navigation is suppressed while an existing player activation can toggle', () => {
  const intent = new navigation.PlaybackTabIntent();
  intent.beforePageChange(2, 0);
  assert.equal(intent.shouldToggle(0), false);
  assert.equal(intent.shouldToggle(0), true);
});

test('center tab click intent belongs to the page and survives custom tab builder recreation', () => {
  const page = fs.readFileSync(path.join(root, 'pages/Index.ets'), 'utf8');
  const button = page.slice(page.indexOf('struct PlaybackTabButton'), page.indexOf('struct Index'));
  assert.doesNotMatch(button, /selectedAtTouchDown|this\.toggle\(/);
  assert.match(page, /private playbackTabIntent: PlaybackTabIntent/);
  assert.match(page, /\.onContentWillChange\(/);
  assert.match(page, /if \(this\.playbackTabIntent\.shouldToggle\(this\.tab\)\) \{ this\.toggle\(\); \}/);
});


const libraryUtils = load('utils/LibraryUtils');
test('track search operates on the current Navidrome song list', () => {
  const tracks = [
    { ...remotePersonalSong('one'), artist: 'Singer', album: 'Mix' },
    { ...remotePersonalSong('two'), artist: 'Singer', album: 'Mix' },
    { ...remotePersonalSong('three'), artist: 'Other', album: 'Else' },
  ];
  const ids = (result) => result.map((track) => track.id);
  assert.deepEqual(ids(libraryUtils.filterLibraryTracks(tracks, '')), tracks.map((track) => track.id));
  assert.deepEqual(ids(libraryUtils.filterLibraryTracks(tracks, ' TOGETHER ')), []);
  assert.deepEqual(ids(libraryUtils.filterLibraryTracks(tracks, 'mix')), [tracks[0].id, tracks[1].id]);
  assert.deepEqual(ids(libraryUtils.filterLibraryTracks(tracks, 'singer')), [tracks[0].id, tracks[1].id]);
});

test('native library title bar overlays the immersive hero and carousel needs no arrow buttons', () => {
  const source = fs.readFileSync(path.join(root, 'components/LibraryHome.ets'), 'utf8');
  const home = source.slice(source.indexOf('  private home()'), source.indexOf('  private albumDetail()'));
  assert.match(home, /Stack\(\{ alignContent: Alignment\.Top \}\)/);
  assert.match(home, /Swiper\(\)/);
  assert.match(source, /\.titleMode\(HdsNavigationTitleMode\.MINI\)/);
  assert.match(home, /\.ignoreLayoutSafeArea\(\[LayoutSafeAreaType\.SYSTEM\], \[LayoutSafeAreaEdge\.TOP\]\)/);
  assert.match(home, /\.height\(this\.heroHeight\(\)\)/);
  assert.match(source, /return this\.topInset \+ 284;/);
  assert.match(source, /top: this\.topInset \+ 76/);
  assert.doesNotMatch(home, /ic_chevron|heroController|this\.filter\(|全部来源/);
  assert.doesNotMatch(source, /showPrevious|showNext/);
});
test('album shelves rely on horizontal swipe instead of arrow buttons', () => {
  const source = fs.readFileSync(path.join(root, 'components/LibraryHome.ets'), 'utf8');
  const shelf = source.slice(source.indexOf('struct AlbumShelf'), source.indexOf('export struct LibraryHome'));
  assert.doesNotMatch(shelf, /ic_chevron|scrollPage|private arrow/);
  assert.match(shelf, /Scroll\(\)/);
  assert.match(shelf, /scrollable\(ScrollDirection\.Horizontal\)/);
});

test('library content scrolls under native headers while other tabs retain their top inset', () => {
  const source = fs.readFileSync(path.join(root, 'pages/Index.ets'), 'utf8');
  const build = source.slice(source.indexOf('  private mainTabs()'));
  const libraryStart = build.indexOf('this.libraryPage()');
  const library = build.slice(build.lastIndexOf('TabContent()', libraryStart), build.indexOf('}.tabBar', libraryStart));
  assert.doesNotMatch(library, /padding\(\{ top:/);
  // The bottom safe area is no longer reserved around the tab content: content
  // reaches the screen bottom and the floating bar carries the inset instead.
  assert.doesNotMatch(build, /\.padding\(\{\s*bottom: this\.getUIContext\(\)\.px2vp\(this\.bottomInsetPx\)/);
  assert.match(build, /barBottomMargin: this\.getUIContext\(\)\.px2vp\(this\.bottomInsetPx\)/);
  assert.equal((build.match(/padding\(\{ top: this\.getUIContext\(\)\.px2vp\(this\.topInsetPx\) \}\)/g) || []).length, 1);
  assert.match(source, /topInset: this\.getUIContext\(\)\.px2vp\(this\.topInsetPx\)/);
  const songs = source.slice(source.indexOf('  private songsPage()'), source.indexOf('  private serverPage()'));
  assert.match(songs, /top: this\.getUIContext\(\)\.px2vp\(this\.topInsetPx\) \+ 72/);
  assert.match(songs, /height\(LayoutPolicy\.matchParent\)/);
  const home = fs.readFileSync(path.join(root, 'components/LibraryHome.ets'), 'utf8');
  assert.equal((home.match(/top: this\.topInset \+ 72/g) || []).length, 1);
  assert.match(home, /AlbumDetailView\(/);
  assert.equal((home.match(/top: this\.topInset \+ 76/g) || []).length, 2);
  assert.doesNotMatch(home, /backHeader|\.padding\(\{ top: this\.topInset \}\)/);
});

test('immersive bottom keeps content under the floating bar on every page', () => {
  const page = fs.readFileSync(path.join(root, 'pages/Index.ets'), 'utf8');
  assert.match(page, /contentEndOffset\(84 \+ this\.getUIContext\(\)\.px2vp\(this\.bottomInsetPx\)\)/);
  assert.match(page, /bottomPadding: 98 \+ this\.getUIContext\(\)\.px2vp\(this\.bottomInsetPx\)/);
  assert.match(page, /margin\(\{ bottom: 60 \+ this\.getUIContext\(\)\.px2vp\(this\.bottomInsetPx\) \}\)/);
  assert.match(page, /bottom: 84 \+ this\.getUIContext\(\)\.px2vp\(this\.bottomInsetPx\)/);
  for (const file of ['components/LibraryHome.ets', 'components/MyLibrary.ets', 'components/AlbumDetailView.ets']) {
    const source = fs.readFileSync(path.join(root, file), 'utf8');
    assert.ok(source.includes("playerBottomInsetPx"), file + ' must observe the bottom safe area');
    assert.match(source, /bottom: \d+ \+ this\.getUIContext\(\)\.px2vp\(this\.bottomInsetPx\)/, file + ' must end its content above the floating bar');
  }
  const browser = fs.readFileSync(path.join(root, 'components/PersonalBrowser.ets'), 'utf8');
  assert.match(browser, /contentEndOffset\(84 \+ this\.getUIContext\(\)\.px2vp\(this\.bottomInsetPx\)\)/);
});

test('player and song list expose no local/import source controls', () => {
  const page = fs.readFileSync(path.join(root, 'pages/Index.ets'), 'utf8');
  const player = page.slice(page.indexOf('  private playerPage()'), page.indexOf('  private playbackProgress()'));
  const rows = page.slice(page.indexOf('  private trackRow('), page.indexOf('  private emptyLibrary()'));
  const songs = page.slice(page.indexOf('  private songsPage()'), page.indexOf('  private serverPage()'));
  for (const section of [player, rows, songs]) {
    assert.doesNotMatch(section, /本地|云端|导入|recordPlayback/);
  }
  // Collection state is not a client-side filter any more: the songs page has
  // no 全部/喜欢 chips, and the favorites destination reads getStarred2.
  assert.doesNotMatch(songs, /songFilter|favoritesOnly/);
  assert.doesNotMatch(page, /favoritesOnly/);
});

test('featured year, duration and play control share one vertically centered action row', () => {
  const source = fs.readFileSync(path.join(root, 'components/LibraryHome.ets'), 'utf8');
  const hero = source.slice(source.indexOf('  private hero('), source.indexOf('  private setupCard()'));
  const actions = hero.slice(hero.indexOf('Row({ space: 6 })'), hero.indexOf(".id('featured-actions')"));
  assert.match(actions, /item\.year/);
  assert.match(actions, /formatTime\(item\.duration\)/);
  assert.match(actions, /Button\(\{ type: ButtonType\.Circle \}\)/);
  assert.match(actions, /ic_play/);
  assert.equal((actions.match(/\.height\(32\)/g) || []).length, 3);
  assert.match(actions, /\.width\(16\)\.height\(16\)/);
  assert.match(hero, /id\('featured-actions'\)\.height\(32\)\.alignItems\(VerticalAlign\.Center\)/);
});

test('native HDS title bar binds to the actual home scroller for immersive gradient blur', () => {
  const source = fs.readFileSync(path.join(root, 'components/LibraryHome.ets'), 'utf8');
  const home = source.slice(source.indexOf('  private home()'), source.indexOf('  private albumDetail()'));
  assert.match(home, /private home\(\) \{\s*Scroll\(this\.homeScroller\)/);
  assert.match(source, /HdsNavigation\(this\.pageStack\)/);
  assert.match(source, /\.bindToScrollable\(\[this\.homeScroller\]\)/);
  assert.match(source, /\.titleBar\(libraryTitleBar\('音乐库'/);
  const options = libraryNavigationStyles.libraryTitleBar('音乐库', 'home', theme);
  assert.equal(options.style.scrollEffectOpts.scrollEffectType, headerEnums.ScrollEffectType.IMMERSIVE_GRADIENT_BLUR);
  assert.equal(options.style.scrollEffectOpts.blurEffectiveStartOffset, 0);
  assert.equal(options.style.scrollEffectOpts.blurEffectiveEndOffset, 56);
  assert.equal(options.style.scrollEffectStyle.backgroundStyle.maskExtraHeight, 32);
  assert.doesNotMatch(source, /headerScrolled|currentOffset\(\)|#F2000000|immersiveHeader|\.onDidScroll\(/);
});

test('native title bar retains Navidrome actions without local import or custom foreground blur', () => {
  const source = fs.readFileSync(path.join(root, 'components/LibraryHome.ets'), 'utf8');
  const build = source.slice(source.lastIndexOf('  build() {'));
  assert.match(build, /libraryTitleBar\('音乐库'/);
  for (const action of ['onSongs', 'reload']) {
    assert.ok(build.includes('action: () => this.' + action + '()'));
  }
  assert.doesNotMatch(build, /onImport|导入音乐/);
  const options = libraryNavigationStyles.libraryTitleBar('音乐库', 'home', theme);
  assert.equal(options.content.divider.showType, headerEnums.DividerShowType.OFF);
  assert.doesNotMatch(build, /\.blur\(|\.backgroundBlurStyle\(|\.linearGradientBlur\(|BlurStrategy\.ENABLE/);
});

test('library title avoids system insets while only the Scroll expands under it', () => {
  const source = fs.readFileSync(path.join(root, 'components/LibraryHome.ets'), 'utf8');
  const home = source.slice(source.indexOf('  private home()'), source.indexOf('  private albumDetail()'));
  const build = source.slice(source.lastIndexOf('  build() {'));
  const options = libraryNavigationStyles.libraryTitleBar('音乐库', 'home', theme);
  assert.equal(options.avoidLayoutSafeArea, true);
  assert.equal(options.enableComponentSafeArea, true);
  assert.equal(options.content.title.mainTitleSize, headerEnums.TitleSize.TITLE_S);
  assert.doesNotMatch(build, /\.ignoreLayoutSafeArea\(/);
  assert.match(home, /\.ignoreLayoutSafeArea\(\[LayoutSafeAreaType\.SYSTEM\], \[LayoutSafeAreaEdge\.TOP\]\)/);
});

test('immersive home Scroll expands its height instead of just shifting a fixed percentage frame', () => {
  const source = fs.readFileSync(path.join(root, 'components/LibraryHome.ets'), 'utf8');
  const home = source.slice(source.indexOf('  private home()'), source.indexOf('  private albumDetail()'));
  const frame = home.slice(home.indexOf(".id('library-home-scroll')"));
  assert.match(frame, /\.height\(LayoutPolicy\.matchParent\)/);
  assert.doesNotMatch(frame, /\.height\('100%'\)/);
  assert.match(source, /\.bindToScrollable\(\[this\.homeScroller\]\)/);
});


test('library header buttons have no dark background before scrolling', () => {
  const options = libraryNavigationStyles.libraryTitleBar('音乐库', 'home', theme);
  const original = options.style.originalStyle.contentStyle;
  assert.equal(original.menuStyle.backgroundColor, 'transparent');
  assert.equal(original.backIconStyle.backgroundColor, 'transparent');
  assert.equal(original.menuStyle.iconColor, '#FFFFFF');
  assert.equal(original.backIconStyle.iconColor, '#FFFFFF');
});



test('library destination headers share styles but keep their own titles, menus and back actions', () => {
  let backCount = 0;
  const action = () => { backCount++; };
  const menus = [{ content: { label: '刷新', action } }];
  const home = libraryNavigationStyles.libraryTitleBar('音乐库', 'home', theme);
  const songs = libraryNavigationStyles.libraryTitleBar('全部歌曲', 'songs', theme, menus, action);
  const recent = libraryNavigationStyles.libraryTitleBar('最近播放', 'recent', theme, [], action);
  assert.equal(home.content.title.mainTitle, '音乐库');
  assert.equal(songs.content.title.mainTitle, '全部歌曲');
  assert.equal(recent.content.title.mainTitle, '最近播放');
  assert.equal(songs.content.title.mainTitleId, 'songs');
  assert.equal(home.content.backIcon, undefined);
  assert.equal(songs.content.menu.value, menus);
  assert.equal(songs.content.backIcon.action, action);
  songs.content.backIcon.action();
  assert.equal(backCount, 1);
  assert.notEqual(home.style, songs.style);
  assert.notEqual(songs.style, recent.style);
  for (const options of [home, songs, recent]) {
    assert.equal(options.avoidLayoutSafeArea, true);
    assert.equal(options.enableComponentSafeArea, true);
    assert.equal(options.style.originalStyle.contentStyle.backIconStyle.backgroundColor, 'transparent');
    assert.equal(options.style.scrollEffectOpts.scrollEffectType, headerEnums.ScrollEffectType.IMMERSIVE_GRADIENT_BLUR);
  }
});

test('each library destination binds its native header to its own real Scroll or List controller', () => {
  const home = fs.readFileSync(path.join(root, 'components/LibraryHome.ets'), 'utf8');
  const page = fs.readFileSync(path.join(root, 'pages/Index.ets'), 'utf8');
  for (const [route, controller, titleId] of [
    ['album-detail', 'albumScroller', 'library-album-title'],
    ['album-shelf', 'shelfScroller', 'library-shelf-title'],
    ['all-songs', 'songsScroller', 'library-songs-title'],
  ]) {
    const start = home.indexOf("name === '" + route + "'");
    const branch = home.slice(start, home.indexOf('.onBackPressed(', start));
    assert.ok(branch.includes('HdsNavDestination()'));
    assert.ok(branch.includes(titleId));
    assert.ok(branch.includes('.bindToScrollable([this.' + controller + '])'));
    assert.ok(branch.includes('libraryTitleBar('));
  }
  assert.match(home, /scroller: this\.albumScroller/);
  const albumView = fs.readFileSync(path.join(root, 'components/AlbumDetailView.ets'), 'utf8');
  assert.match(albumView, /Scroll\(this\.scroller\)/);
  assert.match(home, /Scroll\(this\.shelfScroller\)/);
  assert.match(page, /songsScroller: this\.songsScroller/);
  assert.match(page, /List\(\{ scroller: this\.songsScroller \}\)/);
  assert.doesNotMatch(home, /hideTitleBar\(true\)|backHeader/);
});

test('all-songs search and filters scroll with the list beneath the native title instead of a second fixed header', () => {
  const source = fs.readFileSync(path.join(root, 'pages/Index.ets'), 'utf8');
  const songs = source.slice(source.indexOf('  private songsPage()'), source.indexOf('  private serverPage()'));
  const destination = source.slice(source.indexOf('  private allSongsPage()'), source.indexOf('  private libraryPage()'));
  assert.match(destination, /this\.songsPage\(\)/);
  assert.doesNotMatch(destination, /Text\(|iconButton|padding\(/);
  assert.match(songs, /List\(\{ scroller: this\.songsScroller \}\) \{\s*ListItem\(\)/);
  assert.ok(songs.indexOf('TextInput(') < songs.indexOf('ForEach('));
  assert.match(songs, /height\(LayoutPolicy\.matchParent\)/);
  assert.match(songs, /\.ignoreLayoutSafeArea\(\[LayoutSafeAreaType\.SYSTEM\], \[LayoutSafeAreaEdge\.TOP\]\)/);
  assert.doesNotMatch(songs, /Text\('我的音乐库'\)/);
});
test('all-songs list reads live state instead of a by-value @Builder parameter', () => {
  // ArkUI does not refresh a @Builder whose value parameter changes, so the
  // filtered list must be read inline (the "load more" button would otherwise
  // update the data without re-rendering the rows).
  const page = fs.readFileSync(path.join(root, 'pages/Index.ets'), 'utf8');
  const songs = page.slice(page.indexOf('  private songsPage()'), page.indexOf('  private serverPage()'));
  assert.match(songs, /ForEach\(this\.visibleTracks\(\)/);
  assert.match(songs, /this\.trackRow\(track, index, this\.visibleTracks\(\)\)/);
  assert.doesNotMatch(page, /private songsList\(/);
  assert.doesNotMatch(songs, /songsList\(/);
});


test('destination back buttons retain the native HDS glyph instead of tinting a stroke-only SVG', () => {
  let calls = 0;
  const options = libraryNavigationStyles.libraryTitleBar('最近播放', 'recent', theme, [], () => { calls++; });
  assert.equal(options.content.backIcon.icon, undefined);
  assert.equal(options.content.backIcon.type, headerEnums.IconStyleMode.SMALL);
  options.content.backIcon.action();
  assert.equal(calls, 1);
  assert.equal(options.style.originalStyle.contentStyle.backIconStyle.backgroundColor, 'transparent');
  const source = fs.readFileSync(path.join(root, 'theme/LibraryNavigation.ets'), 'utf8');
  assert.doesNotMatch(source, /app\.media\.ic_chevron_left/);
});


test('album detail uses actual blurred artwork behind a separate sharp cover and foreground controls', () => {
  const source = fs.readFileSync(path.join(root, 'components/AlbumDetailView.ets'), 'utf8');
  const hero = source.slice(source.indexOf('  private albumHero()'), source.indexOf('  build() {'));
  assert.match(hero, /if \(this\.album\?\.cover\) \{\s*Image\(this\.album\.cover\)/);
  assert.match(hero, /\.blur\(32\)\.opacity\(0\.55\)/);
  assert.match(hero, /CoverArt\(\{ source: this\.album\?\.cover \|\| '', edge: 132, radius: 12 \}\)/);
  assert.match(hero, /\[this\.palette\.background, 1\]/);
  assert.match(hero, /top: this\.topInset \+ 76/);
  assert.match(hero, /id\('library-album-hero'\).*height\(this\.heroHeight\(\)\)/);
  assert.match(hero, /\.enabled\(this\.tracks\.length > 0\)/);
  assert.match(hero, /this\.onPlay\(this\.tracks\[0\], this\.tracks, 0\)/);
});
test('featured carousel opens album detail on tap while its play button still plays', () => {
  const home = fs.readFileSync(path.join(root, 'components/LibraryHome.ets'), 'utf8');
  const hero = home.slice(home.indexOf('  private hero('), home.indexOf('  private setupCard()'));
  assert.match(hero, /if \(item\.album\) \{ this\.openAlbum\(item\.album\); \}/);
  assert.match(hero, /id\('featured-play'\)/);
  assert.match(hero, /this\.onPlay\(item\.track, this\.featuredTracks, this\.featuredTracks\.indexOf\(item\.track\)\)/);
  assert.match(home, /album: this\.albumForTrack\(track\)/);
  assert.match(home, /private albumForTrack\(track: Track\): Album \| undefined/);
});

test('short albums and shelves anchor their content at the top instead of adding a centered blank region', () => {
  const source = fs.readFileSync(path.join(root, 'components/LibraryHome.ets'), 'utf8');
  const albumView = fs.readFileSync(path.join(root, 'components/AlbumDetailView.ets'), 'utf8');
  const shelf = source.slice(source.indexOf('  private morePage()'), source.indexOf('  private emptySongsContent()'));
  for (const section of [albumView, shelf]) {
    assert.match(section, /\.align\(Alignment\.TopStart\)/);
    assert.match(section, /\.height\(LayoutPolicy\.matchParent\)/);
  }
});

test('album track list follows the hero without applying another full header inset', () => {
  const source = fs.readFileSync(path.join(root, 'components/AlbumDetailView.ets'), 'utf8');
  const detail = source.slice(source.indexOf('  build() {'));
  assert.ok(detail.indexOf('this.albumHero()') < detail.indexOf('ForEach(this.tracks'));
  assert.doesNotMatch(detail, /padding\(\{[^\n]*top: this\.topInset/);
  assert.match(detail, /top: 12, bottom: 84/);
  assert.match(detail, /this\.onPlay\(track, this\.tracks, index\)/);
});



// Personal-library endpoints and account-safe aggregation (actual service code).
const personalUtils = load('utils/PersonalLibraryUtils');
class PersonalTestFailure extends Error { constructor(message, code = 0) { super(message); this.code = code; } }
const personalServices = load('services/PersonalLibrarySource', { './NavidromeClient': { SubsonicFailure: PersonalTestFailure } });
const personalPrefix = (kind = 'remote') => `${kind}:https://music.example.com:user:`;
const remotePersonalSong = (id, title = id) => ({ ...track(id), id: personalPrefix() + id, remoteId: id, title, artist: 'Artist', album: 'Album', cover: '' });
function personalHarness(clientOverrides = {}, stateOverrides = {}) {
  let state = { accountKey: 'account-A:1', connected: true, username: 'user', ...stateOverrides };
  const calls = [];
  const client = {
    accountPrefix: personalPrefix, accountTrackPrefix: () => personalPrefix(), invalidateLibraryCache() { calls.push(['refresh']); },
    artists: async () => [], artistAlbums: async () => [], albums: async () => [], searchAlbums: async () => [], songs: async () => [],
    genres: async () => [], genreSongs: async () => [], albumTracks: async () => [],
    starred: async () => ({ songs: [], albums: [], artists: [], warning: '' }),
    playlists: async () => [], playlist: async () => ({ playlist: {}, tracks: [] }), radios: async () => [],
    createPlaylist: async (name, ids) => { calls.push(['create', name, ids]); return { name }; },
    addPlaylistSongs: async (id, ids) => { calls.push(['add', id, ids]); },
    renamePlaylist: async (id, name) => { calls.push(['rename', id, name]); }, deletePlaylist: async (id) => { calls.push(['delete', id]); },
    ...clientOverrides,
  };
  const source = new personalServices.PersonalLibrarySource(() => state, () => client);
  return { source, client, calls, setState: (next) => { state = { ...state, ...next }; } };
}

test('personal endpoints load real artists, artist albums, genres and genre songs with encoded parameters', async () => {
  const h = navHarness([undefined,
    subsonicOK({ artists: { index: [{ name: 'A', artist: [{ id: 'artist&1', name: '艺术家', albumCount: 2, coverArt: 'art&1' }] }] } }),
    subsonicOK({ artist: { id: 'artist&1', name: '艺术家', album: [{ id: 'album&1', name: 'Album', duration: 123 }] } }),
    subsonicOK({ genres: { genre: [{ value: '摇滚 & 民谣', songCount: 7, albumCount: 3 }] } }),
    subsonicOK({ songsByGenre: { song: [{ id: 'song', title: 'Song', genre: '摇滚 & 民谣', duration: 42 }] } }),
  ]);
  await h.client.connect('https://music.example.com', 'user', 'pass');
  const artists = await h.client.artists();
  assert.equal(artists[0].name, '艺术家');
  assert.equal(artists[0].remoteId, 'artist&1');
  assert.ok(artists[0].id.startsWith(personalPrefix('artist')));
  assert.equal(new URL(artists[0].cover).searchParams.get('id'), 'art&1');
  const albums = await h.client.artistAlbums('artist&1');
  assert.equal(albums[0].duration, 123000);
  assert.equal(h.requests[2].searchParams.get('id'), 'artist&1');
  const genres = await h.client.genres();
  assert.deepEqual(genres[0], { name: '摇滚 & 民谣', songCount: 7, albumCount: 3 });
  const songs = await h.client.genreSongs(genres[0].name, 100);
  assert.equal(h.requests[4].searchParams.get('genre'), '摇滚 & 民谣');
  assert.equal(h.requests[4].searchParams.get('offset'), '100');
  assert.equal(songs[0].genre, '摇滚 & 民谣');
  assert.equal(songs[0].duration, 42000);
});

test('personal album search uses album pagination rather than song pagination', async () => {
  const h = navHarness([undefined, subsonicOK({ searchResult3: { album: [{ id: 'a', name: 'Found' }] } })]);
  await h.client.connect('https://music.example.com', 'user', 'pass');
  assert.equal((await h.client.searchAlbums('夜 & 海', 24))[0].title, 'Found');
  assert.equal(h.requests[1].searchParams.get('query'), '夜 & 海');
  assert.equal(h.requests[1].searchParams.get('albumOffset'), '24');
  assert.equal(h.requests[1].searchParams.get('songCount'), '0');
});

test('server favorites include artists, albums and songs directly from Navidrome', async () => {
  const h = navHarness([undefined,
    subsonicOK({ starred2: { artist: [{ id: 'ar', name: 'Starred Artist' }], album: [{ id: 'al', name: 'Starred Album' }], song: [{ id: 's', title: 'Starred Song' }] } }),
  ]);
  await h.client.connect('https://music.example.com', 'user', 'pass');
  const starred = await h.client.starred();
  assert.equal(starred.artists[0].name, 'Starred Artist');
  assert.equal(starred.albums[0].title, 'Starred Album');
  assert.equal(starred.songs[0].title, 'Starred Song');
  assert.equal(h.requests.length, 2);
});

test('playlists map entries and mutations invalidate cached lists without losing Unicode or repeated song IDs', async () => {
  const h = navHarness([undefined,
    subsonicOK({ playlists: { playlist: [{ id: 'p', name: 'Before', owner: 'user', songCount: 1, duration: 20 }] } }),
    subsonicOK({ playlist: { id: 'p&2', name: '新 & 歌单', songCount: 2, duration: 25 } }),
    subsonicOK({ playlists: { playlist: [{ id: 'p&2', name: '新 & 歌单', owner: 'user' }] } }),
    subsonicOK(), subsonicOK(), subsonicOK(),
    subsonicOK({ playlist: { id: 'p', name: 'Playlist', entry: [{ id: 's', title: 'Entry', duration: 31 }] } }),
  ]);
  await h.client.connect('https://music.example.com', 'user', 'pass');
  assert.equal((await h.client.playlists())[0].duration, 20000);
  await h.client.playlists(); assert.equal(h.requests.length, 2);
  const created = await h.client.createPlaylist('  新 & 歌单  ', ['s&1', '中文']);
  assert.equal(created.owner, 'user');
  assert.equal(h.requests[2].searchParams.get('name'), '新 & 歌单');
  assert.deepEqual(h.requests[2].searchParams.getAll('songId'), ['s&1', '中文']);
  assert.equal((await h.client.playlists())[0].name, '新 & 歌单');
  await h.client.addPlaylistSongs('p&2', ['a&b', 'c']);
  assert.deepEqual(h.requests[4].searchParams.getAll('songIdToAdd'), ['a&b', 'c']);
  await h.client.renamePlaylist('p&2', '  Rename & Name  ');
  assert.equal(h.requests[5].searchParams.get('name'), 'Rename & Name');
  await h.client.deletePlaylist('p&2'); assert.equal(h.requests[6].searchParams.get('id'), 'p&2');
  assert.equal((await h.client.playlist('p')).tracks[0].duration, 31000);
  const before = h.requests.length;
  await assert.rejects(h.client.createPlaylist(' ')); await assert.rejects(h.client.renamePlaylist('p', ' ')); await assert.rejects(h.client.addPlaylistSongs('p', []));
  assert.equal(h.requests.length, before);
  assert.ok(h.requests.every((url) => !url.searchParams.has('p')));
});

test('empty server categories stay empty instead of inventing sample content', async () => {
  const h = navHarness([undefined]); await h.client.connect('https://music.example.com', 'user', 'pass');
  assert.deepEqual(await h.client.artists(), []); assert.deepEqual(await h.client.genres(), []);
  assert.deepEqual(await h.client.playlists(), []); assert.deepEqual(await h.client.radios(), []);
  const stars = await h.client.starred(); assert.deepEqual(stars.songs, []); assert.deepEqual(stars.albums, []); assert.deepEqual(stars.artists, []);
  await assert.rejects(h.client.playlist('missing'));
});

test('disconnected personal library returns no media and makes no network calls', async () => {
  let requests = 0; const forbidden = async () => { requests++; throw new Error('Must not request'); };
  const h = personalHarness({ artists: forbidden, albums: forbidden, songs: forbidden, genres: forbidden,
    starred: forbidden, playlists: forbidden, radios: forbidden }, { connected: false });
  assert.deepEqual(await h.source.artists(), []);
  assert.deepEqual((await h.source.albums('')).items, []);
  assert.deepEqual((await h.source.songs('')).items, []);
  assert.deepEqual(await h.source.genres(), []);
  assert.match((await h.source.favorites()).warning, /连接 Navidrome/);
  await assert.rejects(h.source.playlists(), /Navidrome/);
  await assert.rejects(h.source.radios(), /Navidrome/);
  assert.equal(requests, 0);
});

test('personal song pagination forwards server offsets without local-track padding', async () => {
  const remote = Array.from({ length: 100 }, (_, i) => remotePersonalSong('r' + i));
  const offsets = [];
  const h = personalHarness({ songs: async (_query, offset) => { offsets.push(offset); return offset === 0 ? remote : [remotePersonalSong('next')]; } });
  const first = await h.source.songs('', 0);
  assert.equal(first.items.length, 100); assert.equal(first.more, true); assert.equal(first.offset, 100);
  const second = await h.source.songs('', first.offset);
  assert.equal(second.items.length, 1); assert.equal(second.more, false); assert.equal(second.offset, 101);
  assert.deepEqual(offsets, [0, 100]);
});

test('late personal-library responses are rejected after account switch', async () => {
  let finish; const h = personalHarness({ songs: () => new Promise((resolve) => { finish = resolve; }) });
  const pending = h.source.songs(''); h.setState({ accountKey: 'account-B:2' }); finish([remotePersonalSong('old')]);
  await assert.rejects(pending, personalServices.PersonalLibraryStale);
});

test('favorites use the current account server response only', async () => {
  const starred = { songs: [remotePersonalSong('one'), remotePersonalSong('two')],
    albums: [{ id: 'album:a', title: 'Album' }], artists: [{ id: 'artist:a', name: 'Artist' }], warning: '' };
  const h = personalHarness({ starred: async () => starred });
  const result = await h.source.favorites();
  assert.equal(result.songs.length, 2);
  assert.equal(result.albums[0].title, 'Album');
  assert.equal(result.artists[0].name, 'Artist');
  assert.equal(result.warning, '');
});

test('playlist edits reject another owner/account and tracks without a server ID or from a foreign account', async () => {
  const h = personalHarness();
  const own = { id: personalPrefix('playlist') + 'p', remoteId: 'p', owner: 'user', name: 'Mine' };
  const foreign = { ...own, id: 'playlist:https://other.example.com:user:p' };
  assert.equal(h.source.canEdit(own), true); assert.equal(h.source.canEdit(foreign), false);
  await assert.rejects(h.source.renamePlaylist(foreign, 'x'));
  await assert.rejects(h.source.deletePlaylist({ ...own, owner: 'someone' }));
  await assert.rejects(h.source.createPlaylist('x', [{ id: 'not-remote', title: 'x', artist: '', album: '', duration: 0, uri: 'https://music.example.com/stream', cover: '' }]));
  await assert.rejects(h.source.addSongs(own, [{ ...remotePersonalSong('s'), id: 'remote:https://other.example.com:user:s' }]));
  assert.equal(h.calls.length, 0);
  await h.source.createPlaylist('New', []); await h.source.addSongs(own, [remotePersonalSong('s'), remotePersonalSong('s')]);
  await h.source.renamePlaylist(own, 'Renamed'); await h.source.deletePlaylist(own);
  assert.deepEqual(h.calls, [['create', 'New', []], ['add', 'p', ['s']], ['rename', 'p', 'Renamed'], ['delete', 'p']]);
});

test('old-account album/artist/playlist routes cannot be read using a new account', async () => {
  const h = personalHarness();
  await assert.rejects(h.source.albumTracks({ id: 'album:https://other.example.com:user:a', remoteId: 'a' }), personalServices.PersonalLibraryStale);
  await assert.rejects(h.source.artistAlbums({ id: 'artist:https://other.example.com:user:a', remoteId: 'a' }), personalServices.PersonalLibraryStale);
  await assert.rejects(h.source.playlist({ id: 'playlist:https://other.example.com:user:p', remoteId: 'p' }), personalServices.PersonalLibraryStale);
});

test('radio playback allows HTTP(S) streams without forwarding server authentication to another host', async () => {
  const h = navHarness([undefined, subsonicOK({ internetRadioStations: { internetRadioStation: [{ id: 'r', name: 'Radio', streamUrl: 'https://radio.example.com/live?q=1' }] } })]);
  await h.client.connect('https://music.example.com', 'user', 'pass');
  const radio = (await h.client.radios())[0];
  const source = personalHarness().source;
  const track = source.radioTrack(radio);
  assert.equal(track.uri, 'https://radio.example.com/live?q=1'); assert.equal(track.remoteId, undefined); assert.equal(track.duration, 0);
  const requests = h.requests.length; await h.client.scrobble(track, true); assert.equal(h.requests.length, requests);
  for (const url of ['file:///secret', 'javascript:alert(1)', 'data:audio/mp3;base64,a', 'https://user:password@radio.example.com/live', 'https://']) {
    assert.equal(personalUtils.safeRadioUrl(url), ''); assert.throws(() => source.radioTrack({ ...radio, streamUrl: url }));
  }
});

test('My page has real reference-library entries and the server form appears only in native Settings', () => {
  const page = fs.readFileSync(path.join(root, 'pages/Index.ets'), 'utf8');
  const my = fs.readFileSync(path.join(root, 'components/MyLibrary.ets'), 'utf8');
  const build = page.slice(page.indexOf('  private mainTabs()'));
  assert.match(build, /this\.myPage\(\)/); assert.doesNotMatch(build, /this\.serverPage\(\)/);
  assert.match(page, /settingsContent: \(\): void => \{ this\.serverPage\(\); \}/);
  assert.match(page, /Scroll\(this\.settingsScroller\)/);
  assert.match(my, /name === 'my-settings'/); assert.match(my, /HdsNavDestination\(\) \{ this\.settingsContent\(\)/);
  for (const kind of ['artists', 'songs', 'albums', 'genres', 'favorites', 'playlists']) { assert.ok(my.includes("'" + kind + "'")); }
  for (const kind of ['radios']) { assert.ok(!my.includes("'" + kind + "'")); }
  assert.doesNotMatch(my, /login-server|login-password|TextInput\(\{[^\n]*serverUrl|http:\/\/|https:\/\//);
  assert.match(page, /this\.tab === 2 && this\.myBack\(\)/);
  assert.doesNotMatch(my, /private profile\(|my-library-search|loadedSongCount|loadedFavoriteCount|搜索歌曲、歌手、专辑/);
});

test('all personal pages share native safe gradient-blur headers and no component owns another audio engine', () => {
  for (const name of ['MyLibrary', 'PersonalBrowser']) {
    const component = fs.readFileSync(path.join(root, 'components/' + name + '.ets'), 'utf8');
    assert.match(component, /libraryTitleBar\(/); assert.match(component, /bindToScrollable\(/);
    assert.match(component, /height\(LayoutPolicy\.matchParent\)/); assert.match(component, /ignoreLayoutSafeArea\(/);
    assert.doesNotMatch(component, /new MusicPlayer|new PlaybackRuntime|player\.release|player\.pause/);
  }
  const album = fs.readFileSync(path.join(root, 'components/AlbumDetailView.ets'), 'utf8');
  assert.doesNotMatch(album, /HdsNavigation\(|HdsNavDestination\(|NavPathStack/);
  for (const name of ['LibraryHome', 'PersonalBrowser']) { assert.ok(fs.readFileSync(path.join(root, 'components/' + name + '.ets'), 'utf8').includes('AlbumDetailView({')); }
});

test('playlist destructive actions require confirmation and stale dialogs cannot act after account/navigation changes', () => {
  const browser = fs.readFileSync(path.join(root, 'components/PersonalBrowser.ets'), 'utf8');
  const deletion = browser.slice(browser.indexOf('  private async confirmDelete()'), browser.indexOf('  @Builder', browser.indexOf('  private async confirmDelete()')));
  assert.ok(deletion.indexOf('const epoch = this.epoch') < deletion.indexOf('showDialog('));
  assert.ok(deletion.indexOf('epoch !== this.epoch') < deletion.indexOf('source.deletePlaylist('));
  assert.match(deletion, /result\.index !== 1/); assert.match(deletion, /this\.editable\(\)/);
  assert.match(browser, /const eligible = page\.items\.filter\(\(track: Track\) => !!track\.remoteId\)/);
});

test('new personal-library icons follow the filled 24px asset set', () => {
  for (const name of ['artist', 'album', 'genre', 'radio', 'settings', 'add']) {
    const svg = fs.readFileSync(path.resolve(root, '../resources/base/media/ic_' + name + '.svg'), 'utf8');
    assert.match(svg, /viewBox="0 0 24 24"/); assert.match(svg, /fill="#FFFFFF"/);
    assert.doesNotMatch(svg, /<image|http[^:]*:.*href|stroke-width/);
  }
});


test('radio identity remains stable across UI/account revision changes for the same server account', () => {
  const h = personalHarness();
  const station = { id: 'r', name: 'Station', streamUrl: 'https://radio.example.com/live' };
  const before = h.source.radioTrack(station).id;
  h.setState({ accountKey: 'account-A:2' });
  assert.equal(h.source.radioTrack(station).id, before);
  assert.ok(before.startsWith(personalPrefix('radio')));
});

test('playlist details use actual entry counts and durations when optional summary metadata is missing', async () => {
  const h = navHarness([undefined, subsonicOK({ playlist: { id: 'p', name: 'P', entry: [
    { id: 'a', title: 'A', duration: 20 }, { id: 'b', title: 'B', duration: 30 },
  ] } })]);
  await h.client.connect('https://music.example.com', 'user', 'pass');
  const detail = await h.client.playlist('p');
  assert.equal(detail.playlist.songCount, 2); assert.equal(detail.playlist.duration, 50000);
});


test('personal list pagination uses the committed search and playlist duplicate entries retain distinct UI keys', () => {
  const source = fs.readFileSync(path.join(root, 'components/PersonalBrowser.ets'), 'utf8');
  const more = source.slice(source.indexOf('  private async more()'), source.indexOf('  private songMode()'));
  assert.match(more, /source\.albums\(this\.loadedQuery, this\.pageOffset\)/);
  assert.match(more, /source\.songs\(this\.loadedQuery, this\.pageOffset\)/);
  assert.match(source, /more \? this\.selectionLoadedQuery : this\.selectionQuery/);
  assert.match(source, /\(track: Track, index: number\) => track\.id \+ ':' \+ index/);
  assert.match(source, /\.onShown\(/);
  assert.match(source, /this\.hasShown && !this\.loading && !this\.saving/);
});


test('media card receives decoded artwork, never its token-bearing cover URL', async () => {
  const cover = fakePixelMap('cover');
  const h = backgroundHarness({ loadArtwork: async () => cover });
  await h.support.begin(backgroundTrack());
  assert.equal(h.metadata[0].mediaImage, h.placeholder);
  assert.equal(JSON.stringify(h.metadata[0]).includes('SECRET'), false);
  await h.support.flushArtwork();
  assert.equal(h.artworkLoads.length, 1);
  assert.equal(h.metadata.at(-1).mediaImage, cover);
  assert.equal(JSON.stringify(h.metadata).includes('SECRET'), false);
  await h.support.destroy();
  assert.equal(cover.released, 1);
  assert.equal(h.placeholder.released, 1);
});

test('media card keeps the placeholder when cover decoding fails', async () => {
  const h = backgroundHarness({ loadArtwork: async () => undefined });
  await h.support.begin(backgroundTrack());
  await h.support.flushArtwork();
  assert.equal(h.metadata.length, 1);
  assert.equal(h.metadata[0].mediaImage, h.placeholder);
  await h.support.destroy();
  assert.equal(h.placeholder.released, 1);
});

test('media key events handle play/pause once and ignore release or duplicate key-down', async () => {
  const h = backgroundHarness();
  await h.support.begin(backgroundTrack());
  const key = (code, pressedTime = 100, action = mediaInputMock.Action.DOWN) => ({ action, key: { code, pressedTime } });
  h.mediaHandlers.handleKeyEvent(key(mediaInputMock.KeyCode.KEYCODE_MEDIA_PLAY_PAUSE));
  h.mediaHandlers.handleKeyEvent(key(mediaInputMock.KeyCode.KEYCODE_MEDIA_PLAY_PAUSE));
  h.mediaHandlers.handleKeyEvent(key(mediaInputMock.KeyCode.KEYCODE_MEDIA_PLAY_PAUSE, 100, mediaInputMock.Action.UP));
  h.mediaHandlers.handleKeyEvent(key(mediaInputMock.KeyCode.KEYCODE_MEDIA_PLAY_PAUSE));
  h.mediaHandlers.handleKeyEvent(key(mediaInputMock.KeyCode.KEYCODE_MEDIA_PAUSE, 200));
  h.mediaHandlers.handleKeyEvent(key(mediaInputMock.KeyCode.KEYCODE_MEDIA_PLAY, 300));
  h.mediaHandlers.handleKeyEvent(key(mediaInputMock.KeyCode.KEYCODE_MEDIA_NEXT, 400));
  h.mediaHandlers.handleKeyEvent(key(mediaInputMock.KeyCode.KEYCODE_MEDIA_PREVIOUS, 500));
  h.mediaHandlers.handleKeyEvent(key(mediaInputMock.KeyCode.KEYCODE_MEDIA_STOP, 600));
  assert.deepEqual(h.commands, ['toggle', 'toggle', 'pause', 'play', 'next', 'previous', 'stop']);
  await h.support.destroy();
});

test('pause during a pending background/play setup immediately reaches the decoder and cannot be overridden by play completion', async () => {
  const h = runtimeHarness();
  let releaseGate;
  const gate = new Promise((resolve) => { releaseGate = resolve; });
  h.support.begin = () => gate;
  const playing = h.runtime.play(track('loading-a'), [track('loading-a')]);
  await new Promise((resolve) => setImmediate(resolve));
  const paused = h.runtime.toggle();
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal(h.engine.pauses, 1);
  assert.equal(h.runtime.snapshot().state.playing, false);
  releaseGate();
  await playing; await paused; await h.runtime.flush();
  assert.equal(h.runtime.snapshot().state.playing, false);
  assert.equal(h.runtime.snapshot().state.loading, false);
  assert.equal(h.support.updates.at(-1).playing, false);
  assert.equal(h.engine.releases, 0);
  await h.runtime.shutdown();
});

test('media pause is synchronized to AVPlaybackState after the decoder pauses', async () => {
  const h = backgroundHarness();
  await h.support.begin(backgroundTrack());
  h.support.update(backgroundTrack(), { playing: true, loading: false, position: 1200, duration: 180000 }, 0);
  await h.support.flush();
  h.support.update(backgroundTrack(), { playing: false, loading: false, position: 1500, duration: 180000 }, 0);
  await h.support.flush();
  assert.equal(h.playbackStates.at(-1).state, 3);
  assert.ok(h.playbackStates.some((state) => state.state === 3 && state.position?.elapsedTime === 1500));
  assert.notEqual(h.playbackStates.at(-1).speed, 0);
  await h.support.destroy();
});


test('MediaArtwork fetches remote covers without HTTP cache and decodes a bounded PixelMap', async () => {
  const calls = { request: 0, destroy: 0, decode: 0, sourceRelease: 0, pixels: fakePixelMap('remote-cover') };
  class Source { async createPixelMap(options) { calls.decode++; calls.options = options; return calls.pixels; } async release() { calls.sourceRelease++; } }
  const { MediaArtwork } = load('services/MediaArtwork', {
    '@kit.NetworkKit': { http: {
      RequestMethod: { GET: 'GET' }, HttpDataType: { ARRAY_BUFFER: 'ARRAY_BUFFER' },
      createHttp: () => ({ async request(url, options) { calls.request++; calls.url = url; calls.requestOptions = options; return { responseCode: 200, result: new ArrayBuffer(16) }; }, destroy() { calls.destroy++; } }),
    } },
    '@kit.ImageKit': { image: { createImageSource: () => new Source(), PixelMapFormat: { RGBA_8888: 3 },
      async createPixelMap() { return fakePixelMap('placeholder'); } } },
  });
  const cover = await new MediaArtwork().load({ id: 'a', cover: 'https://music.example.com/art?t=SECRET', uri: '' });
  assert.equal(cover, calls.pixels); assert.equal(calls.request, 1); assert.equal(calls.url.includes('SECRET'), true);
  assert.equal(calls.requestOptions.usingCache, false); assert.equal(calls.requestOptions.maxLimit, 4 * 1024 * 1024);
  assert.equal(calls.decode, 1); assert.deepEqual(calls.options.desiredSize, { width: 512, height: 512 });
  assert.equal(calls.sourceRelease, 1); assert.equal(calls.destroy, 1);
});

test('MediaArtwork cancellation prevents a late decoded cover from updating the caller', async () => {
  let finish;
  const source = { async createPixelMap() { return new Promise((resolve) => { finish = () => resolve(fakePixelMap('late')); }); }, async release() {} };
  const { MediaArtwork } = load('services/MediaArtwork', {
    '@kit.NetworkKit': { http: {
      RequestMethod: { GET: 'GET' }, HttpDataType: { ARRAY_BUFFER: 'ARRAY_BUFFER' },
      createHttp: () => ({ async request() { return { responseCode: 200, result: new ArrayBuffer(8) }; }, destroy() {} }),
    } },
    '@kit.ImageKit': { image: { createImageSource: () => source, PixelMapFormat: { RGBA_8888: 3 },
      async createPixelMap() { return fakePixelMap('placeholder'); } } },
  });
  const artwork = new MediaArtwork();
  const pending = artwork.load({ id: 'a', cover: 'https://music.example.com/art', uri: '' });
  await new Promise((resolve) => setImmediate(resolve));
  artwork.cancel(); finish();
  assert.equal(await pending, undefined);
});


test('late timeUpdate after pause cannot publish PLAY to the system media card', async () => {
  const h = playerHarness();
  const states = [];
  h.engine.onChange = (state) => states.push(state);
  await h.engine.play(track('a'));
  await h.players[0].emit('playing');
  await h.engine.pause();
  h.players[0].state = 'playing'; // Simulate a queued timeUpdate before paused transition.
  h.players[0].time(9000);
  assert.equal(states.at(-1).playing, false);
  await h.engine.release();
});

test('background task stop cannot leave the media card in PLAY state', async () => {
  const h = backgroundHarness();
  await h.support.begin(backgroundTrack());
  h.support.update(backgroundTrack(), { playing: true, loading: false, position: 1000, duration: 180000 }, 0, true);
  await h.support.flush();
  h.support.update(backgroundTrack(), { playing: false, loading: false, position: 2000, duration: 180000 }, 0, true);
  await h.support.flush();
  assert.equal(h.stops(), 1);
  assert.equal(h.playbackStates.at(-1).state, 3);
  assert.notEqual(h.playbackStates.at(-1).speed, 0);
  assert.ok(h.playbackStates.filter((state) => state.state === 3).length >= 2);
  await h.support.destroy();
});

test('forced playback transitions bypass the timeUpdate throttle', async () => {
  const h = backgroundHarness();
  await h.support.begin(backgroundTrack());
  const playing = { playing: true, loading: false, position: 0, duration: 180000 };
  h.support.update(backgroundTrack(), playing, 0);
  h.support.update(backgroundTrack(), playing, 0);
  await h.support.flush();
  const before = h.playbackStates.length;
  h.support.update(backgroundTrack(), playing, 0, true);
  await h.support.flush();
  assert.equal(h.playbackStates.length, before + 1);
  await h.support.destroy();
});


test('paused and buffering AVPlaybackState never send the invalid speed zero value', async () => {
  const h = backgroundHarness();
  await h.support.begin(backgroundTrack());
  h.support.update(backgroundTrack(), { playing: false, loading: true, position: 0, duration: 180000 }, 0, true);
  await h.support.flush();
  for (const state of h.playbackStates) {
    if (state.state !== 2) { assert.equal(state.speed, undefined); }
  }
  await h.support.destroy();
});

test('sleep timer lives in the playback runtime and is cleared on stop', async () => {
  const h = runtimeHarness();
  await h.runtime.play(track('a'), [track('a')]);
  h.runtime.setSleepTimer(30);
  assert.equal(h.runtime.snapshot().sleepTimerMinutes, 30);
  assert.ok(h.runtime.snapshot().sleepTimerEndsAt > Date.now());
  h.runtime.setSleepTimer(0);
  assert.equal(h.runtime.snapshot().sleepTimerMinutes, 0);
  assert.equal(h.runtime.snapshot().sleepTimerEndsAt, 0);
  h.runtime.setSleepTimer(15);
  await h.runtime.shutdown();
  assert.equal(h.runtime.snapshot().sleepTimerMinutes, 0);
  assert.equal(h.runtime.snapshot().sleepTimerEndsAt, 0);
});

test('player options expose compact timer, mode and add-to-playlist actions', () => {
  const page = fs.readFileSync(path.join(root, 'pages/Index.ets'), 'utf8');
  const actions = page.slice(page.indexOf('  private actionsSheet()'), page.indexOf('  private playerSheet()'));
  assert.match(actions, /Image\(\$r\('app\.media\.ic_timer'\)\)/);
  assert.match(actions, /Image\(\$r\('app\.media\.ic_mode'\)\)/);
  assert.match(actions, /Image\(\$r\('app\.media\.ic_playlist_add'\)\)/);
  // Highlighted state must be read live instead of passed into a by-value
  // @Builder parameter, otherwise the selection never refreshes.
  assert.doesNotMatch(page, /private actionCircle\(|private modeOption\(|private timerChip\(/);
  assert.match(actions, /this\.playerPanel === 'timer' \? this\.palette\.onPrimary/);
  assert.match(actions, /this\.playerPanel === 'mode' \? this\.palette\.onPrimary/);
  assert.match(actions, /this\.playerPanel === 'playlist' \? this\.palette\.onPrimary/);
  const modes = page.slice(page.indexOf('  private modePanel()'), page.indexOf('  private timerPanel()'));
  for (const index of [0, 1, 2]) {
    assert.ok(modes.includes("this.mode === " + index + " ? '●' : '○'"), 'mode ' + index + ' highlight must read live state');
  }
  assert.match(page, /this\.player\.setSleepTimer\(\d+\)/);
  assert.match(page, /this\.personalSource\.addSongs\(playlist, \[track\]\)/);
  assert.match(page, /this\.personalSource\.createPlaylist\(trimmed, \[track\]\)/);
  for (const icon of ['ic_timer', 'ic_mode', 'ic_playlist_add']) {
    const svg = fs.readFileSync(path.resolve(root, '../resources/base/media', icon + '.svg'), 'utf8');
    assert.match(svg, /fill="#FFFFFF"/, icon + ' must be a tintable solid icon');
  }
});

test('queue sheet shares the compact sheet style and has no icon controls', () => {
  const page = fs.readFileSync(path.join(root, 'pages/Index.ets'), 'utf8');
  const queue = page.slice(page.indexOf('  private queueSheet()'), page.indexOf('  private playbackTab()'));
  assert.match(queue, /width\(36\)\.height\(4\)\.borderRadius\(2\)/);
  assert.doesNotMatch(queue, /iconButton|ic_close/);
  assert.match(queue, /Text\('播放队列'\)/);
  assert.match(queue, /List\(\{ space: 2, scroller: this\.queueScroller \}\)/);
});
test('player sheets serialize opening after a dismiss to avoid the close race', () => {
  const page = fs.readFileSync(path.join(root, 'pages/Index.ets'), 'utf8');
  assert.match(page, /@Watch\('onSheetVisibilityChanged'\) queueVisible/);
  assert.match(page, /private presentPlayerSheet\(showOptions: boolean\): void/);
  assert.match(page, /if \(elapsed < 320\)/);
  assert.match(page, /this\.pendingSheetOpen = setTimeout/);
  assert.match(page, /private openModes\(\): void \{[^}]*this\.presentPlayerSheet\(true\); \}/);
  assert.match(page, /private openQueue\(\): void \{ this\.presentPlayerSheet\(false\); \}/);
});

test('playlist editor sheet uses the compact sheet chrome', () => {
  const source = fs.readFileSync(path.join(root, 'components/PersonalBrowser.ets'), 'utf8');
  const editor = source.slice(source.indexOf('  private editor()'), source.indexOf('  build() {'));
  assert.match(editor, /width\(36\)\.height\(4\)\.borderRadius\(2\)/);
  assert.doesNotMatch(editor, /ic_close/);
  assert.match(editor, /fontSize\(18\)\.fontWeight\(FontWeight\.Medium\)/);
  assert.match(editor, /padding\(\{ left: 16, right: 16, bottom: 16 \}\)/);
});

test('a timeUpdate while preparing keeps the spinner instead of flashing play', async () => {
  const h = playerHarness();
  const states = [];
  h.engine.onChange = (state) => states.push(state);
  await h.engine.play(track('a'));
  // Playback is still preparing and shouldPlay is true: a timeUpdate must not
  // downgrade the UI to playing=false/loading=false (which shows the play glyph).
  h.players[0].time(500);
  assert.equal(states.some((state) => !state.playing && !state.loading), false);
  await h.players[0].emit('initialized');
  assert.equal(states.at(-1).playing, true);
  assert.equal(states.at(-1).loading, false);
  await h.engine.release();
});

test('creating or adding to a playlist is guarded against double submission', () => {
  const page = fs.readFileSync(path.join(root, 'pages/Index.ets'), 'utf8');
  const add = page.slice(page.indexOf('  private async addCurrentToPlaylist('), page.indexOf('  private async createPlaylistAndAdd('));
  const create = page.slice(page.indexOf('  private async createPlaylistAndAdd('), page.indexOf('  @Builder\n  private playerHeader()'));
  for (const [name, body] of [['add', add], ['create', create]]) {
    assert.match(body, /this\.pickerSaving\) \{ return; \}/, name + ' must ignore re-entry');
    assert.match(body, /this\.pickerSaving = true;/, name + ' must mark saving');
    assert.match(body, /finally \{\s*if \(epoch === this\.pickerMutationEpoch && this\.pickerAccountMatches\(account\)\)/, name + ' must only release its own account mutation lock');
  }
  assert.match(page, /enabled\(!this\.pickerSaving &&/);
  assert.match(page, /this\.pickerSaving \? '正在保存…' : '新建并加入'/);
});

test('playlist picker drops stale data before loading and on account change', () => {
  const page = fs.readFileSync(path.join(root, 'pages/Index.ets'), 'utf8');
  const load = page.slice(page.indexOf('  private async loadPickerPlaylists('), page.indexOf('  private async addCurrentToPlaylist('));
  assert.ok(load.indexOf('this.pickerPlaylists = [];') < load.indexOf('await this.personalSource.playlists()'), 'must clear before loading');
  assert.match(load, /const epoch = \+\+this\.pickerEpoch;/);
  assert.match(load, /if \(epoch !== this\.pickerEpoch \|\| !this\.connected\) \{ return; \}/);
  assert.match(load, /error instanceof PersonalLibraryStale/);
  const reset = page.slice(page.indexOf('  private resetPlaylistPicker()'), page.indexOf('  private async loadPickerPlaylists('));
  assert.match(reset, /this\.pickerPlaylists = \[\];/);
  const adopt = page.slice(page.indexOf('  private async adoptClient('), page.indexOf('  private async loadInitialSongs('));
  assert.ok(adopt.includes('this.resetPlaylistPicker();'), 'account adoption must clear the picker');
  const disconnect = page.slice(page.indexOf('  private async disconnect('), page.indexOf('  private async tracksForAlbum('));
  assert.ok(disconnect.includes('this.resetPlaylistPicker();'), 'disconnect must clear the picker');
});

test('library destinations restore data from route params after a rebuild', () => {
  const home = fs.readFileSync(path.join(root, 'components/LibraryHome.ets'), 'utf8');
  assert.match(home, /private async restoreAlbum\(album: Album\)/);
  assert.match(home, /private async restoreShelf\(route: AlbumShelfRouteParam\)/);
  assert.match(home, /\.onShown\(\(\) => \{\s*const routeAlbum = param as Album;\s*if \(routeAlbum && \(!this\.detail \|\| this\.detail\.id !== routeAlbum\.id\)\) \{ this\.restoreAlbum\(routeAlbum\); \}\s*\}\)/);
  assert.match(home, /onShown\(\(\) => \{[\s\S]*restoreShelf\(route\)/);
});

// ---------------------------------------------------------------------------
// Vertical song pager: target selection, preview/commit identity, gestures.
// ---------------------------------------------------------------------------
test('queue paging wraps across both ends and keeps duplicate positions distinct', () => {
  const paging = load('utils/PlaybackPaging');
  const q = [track('a'), track('b'), track('a')];
  assert.equal(paging.stepTarget(q, 0, 0, 1, 5, 0).index, 1);
  assert.equal(paging.stepTarget(q, 2, 0, 1, 5, 0).index, 0);
  assert.equal(paging.stepTarget(q, 0, 0, -1, 5, 0).index, 2);
  assert.equal(paging.stepTarget(q, 2, 0, -1, 5, 0).index, 1);
  const first = paging.targetFor(q, 0, 5, 0);
  const last = paging.targetFor(q, 2, 5, 0);
  assert.notEqual(first.key, last.key);
  assert.equal(first.key, '5:0:a');
  assert.equal(last.key, '5:2:a');
  assert.equal(paging.resolveQueueIndex(q, track('a')), 0);
  assert.equal(paging.resolveQueueIndex(q, track('a'), 2), 2);
  assert.equal(paging.stepTarget([track('a')], 0, 0, 1, 5, 0), undefined);
  assert.equal(paging.stepTarget([], 0, 0, 1, 5, 0), undefined);
});

test('repeat-one allows manual paging and random never previews the current entry', () => {
  const paging = load('utils/PlaybackPaging');
  const q = [track('a'), track('b'), track('c')];
  assert.equal(paging.stepTarget(q, 1, 1, 1, 2, 0).track.id, 'c');
  assert.equal(paging.stepTarget(q, 1, 1, -1, 2, 0).track.id, 'a');
  const seen = new Set();
  for (let i = 0; i < 60; i++) {
    const target = paging.stepTarget(q, 1, 2, 1, 2, 0);
    assert.notEqual(target.index, 1, 'random preview must not be the current entry');
    assert.equal(paging.targetFor(q, target.index, 2, 0).key, target.key);
    seen.add(target.index);
  }
  assert.equal(seen.size, 2);
});

test('a cancelled drag only snaps back and never flips the page', () => {
  const paging = load('utils/PlaybackPaging');
  const h = 600;
  assert.equal(paging.resolveSwipe(40, 120, h), 0);
  assert.equal(paging.resolveSwipe(-40, -120, h), 0);
  assert.equal(paging.resolveSwipe(-200, 0, h), 1);
  assert.equal(paging.resolveSwipe(200, 0, h), -1);
  assert.equal(paging.resolveSwipe(-20, -1200, h), 1, 'fast upward fling flips');
  assert.equal(paging.resolveSwipe(20, 1200, h), -1, 'fast downward fling flips');
  assert.equal(paging.resolveSwipe(-40, 0, 0), 0, 'unmeasured page cannot flip');
});

test('a previewed random neighbour is exactly the track that gets committed', async () => {
  const h = runtimeHarness();
  await h.runtime.play(track('a'), [track('a'), track('b'), track('c'), track('d')]);
  h.runtime.setMode(2);
  const preview = h.runtime.snapshot().next;
  assert.equal(h.runtime.snapshot().next.key, preview.key, 'preview must stay stable between renders');
  const before = h.runtime.snapshot().sequence;
  assert.equal(h.runtime.commit(preview), true);
  const after = h.runtime.snapshot();
  assert.equal(after.current.id, preview.track.id);
  assert.equal(after.currentIndex, preview.index);
  assert.equal(after.sequence, before + 1);
  await h.runtime.flush();
  await h.runtime.shutdown();
});

test('committing the current page or a stale queue target does not play again', async () => {
  const h = runtimeHarness();
  await h.runtime.play(track('a'), [track('a'), track('b'), track('c')]);
  await h.runtime.flush();
  const snap = h.runtime.snapshot();
  const begins = h.support.begins.length;
  assert.equal(h.runtime.commit(snap.currentTarget), false, 're-centre must be a no-op');
  await h.runtime.flush();
  assert.equal(h.support.begins.length, begins);
  const next = h.runtime.snapshot().next;
  assert.equal(h.runtime.commit(next), true);
  const seq = h.runtime.snapshot().sequence;
  assert.equal(h.runtime.commit(next), false, 'same page twice commits once');
  assert.equal(h.runtime.snapshot().sequence, seq);
  const stale = h.runtime.snapshot().next;
  await h.runtime.play(track('x'), [track('x'), track('y')]);
  assert.equal(h.runtime.commit(stale), false, 'queue change invalidates old pages');
  assert.equal(h.runtime.snapshot().current.id, 'x');
  await h.runtime.flush();
  await h.runtime.shutdown();
});

test('rapid page commits only let the last selection reach the audio engine', async () => {
  const h = runtimeHarness();
  await h.runtime.play(track('a'), [track('a'), track('b'), track('c')]);
  const first = h.runtime.snapshot().next;
  h.runtime.commit(first);
  const second = h.runtime.snapshot().next;
  h.runtime.commit(second);
  await h.runtime.flush();
  const snap = h.runtime.snapshot();
  assert.equal(snap.current.id, 'c');
  assert.equal(snap.state.playing, true);
  assert.equal(h.engine.current.id, 'c');
  const began = h.support.begins.filter((id, i, all) => i === 0 || all[i - 1] !== id);
  assert.deepEqual(began, ['a', 'c']);
  await h.runtime.shutdown();
});

test('empty, single-song and duplicate queues stay aligned without phantom pages', async () => {
  const h = runtimeHarness();
  let snap = h.runtime.snapshot();
  assert.equal(snap.currentIndex, -1);
  assert.equal(snap.previous, undefined);
  assert.equal(snap.next, undefined);
  h.runtime.skip(1);
  assert.equal(h.runtime.snapshot().current, undefined);

  await h.runtime.play(track('a'), [track('a'), track('a'), track('b')], 1);
  snap = h.runtime.snapshot();
  assert.equal(snap.currentIndex, 1);
  assert.equal(snap.previous.index, 0);
  assert.equal(snap.next.index, 2);
  const queueVersion = snap.queueVersion;
  h.runtime.skip(1);
  assert.equal(h.runtime.snapshot().queueVersion, queueVersion, 'paging must not replace the queue');
  assert.equal(h.runtime.snapshot().current.id, 'b');

  await h.runtime.play(track('b'), [track('b')]);
  snap = h.runtime.snapshot();
  assert.equal(snap.previous, undefined);
  assert.equal(snap.next, undefined);
  h.runtime.skip(1);
  assert.equal(h.runtime.snapshot().current.id, 'b', 'manual swipe must not replay a lone song');
  h.engine.complete();
  await h.runtime.flush();
  assert.equal(h.runtime.snapshot().current.id, 'b', 'natural completion still loops a lone song');
  assert.equal(h.runtime.snapshot().state.playing, true);
  await h.runtime.shutdown();
});

test('subscribing or rebuilding the player view never restarts playback', async () => {
  const h = runtimeHarness();
  await h.runtime.play(track('a'), [track('a'), track('b')]);
  await h.runtime.flush();
  const before = h.runtime.snapshot();
  const begins = h.support.begins.slice();
  const seen = [];
  const close = h.runtime.subscribe((snapshot) => seen.push(snapshot));
  assert.equal(seen[0].sequence, before.sequence);
  h.runtime.snapshot();
  h.runtime.snapshot();
  assert.equal(h.runtime.snapshot().sequence, before.sequence);
  assert.deepEqual(h.support.begins, begins);
  close();
  await h.runtime.shutdown();
});

test('the listening tab pages the whole song body instead of panning the cover', () => {
  const page = fs.readFileSync(path.join(root, 'pages/Index.ets'), 'utf8');
  const player = page.slice(page.indexOf('  private playerPage()'), page.indexOf('  private playbackProgress()'));
  assert.doesNotMatch(player, /PanGesture/);
  assert.match(player, /PlayerPager\(\{/);
  assert.match(player, /PlayerSongPage\(\{/);
  const pager = fs.readFileSync(path.join(root, 'components/PlayerPager.ets'), 'utf8');
  assert.match(pager, /PanGesture\(\{ direction: PanDirection\.Vertical/);
  assert.match(pager, /translate\(\{ y: this\.pageOffset \+ \(this\.slot\.position - 1\) \* this\.pageHeight \}\)/);
  assert.match(pager, /resolveSwipe\(this\.pageOffset, [^,]+, this\.pageHeight\)/);
  const songPage = fs.readFileSync(path.join(root, 'components/PlayerSongPage.ets'), 'utf8');
  assert.match(songPage, /CoverArt\(\{ source: this\.cover, edge: this\.coverEdge, radius: 14 \}\)/);
  assert.doesNotMatch(songPage, /this\.player|PlaybackRuntime/);
});

// ---------------------------------------------------------------------------
// Pager regressions: idempotent mode, duplicate positions, stale targets.
// ---------------------------------------------------------------------------
test('targets carry the playback generation and duplicate positions stay distinct', () => {
  const paging = load('utils/PlaybackPaging');
  const q = [track('a'), track('a'), track('b')];
  const first = paging.targetFor(q, 0, 9, 4);
  const second = paging.targetFor(q, 1, 9, 4);
  assert.equal(first.generation, 4);
  assert.notEqual(first.key, second.key);
  const two = paging.buildQueueWindow([track('a'), track('b')], 0, 0, 5, 0);
  assert.equal(two.previous.index, 1);
  assert.equal(two.next.index, 1);
  // The two neighbours are the same queue entry, so the pager must key
  // rendered pages by slot id, not by QueueTarget.key.
  assert.equal(two.previous.key, two.next.key);
});

test('choosing the already-active random mode keeps the previewed neighbours stable', async () => {
  const h = runtimeHarness();
  await h.runtime.play(track('a'), [track('a'), track('b'), track('c'), track('d'), track('e')]);
  h.runtime.setMode(2);
  const snapshot = h.runtime.snapshot();
  const preview = snapshot.next;
  const generation = snapshot.currentTarget.generation;
  h.runtime.setMode(2);
  const again = h.runtime.snapshot();
  assert.equal(again.next.key, preview.key);
  assert.equal(again.currentTarget.generation, generation, 'a no-op setMode must not reroll targets');
  h.runtime.skip(1);
  assert.equal(h.runtime.snapshot().current.id, preview.track.id);
  await h.runtime.flush();
  await h.runtime.shutdown();
});

test('changing the mode does invalidate the previously previewed target', async () => {
  const h = runtimeHarness();
  await h.runtime.play(track('a'), [track('a'), track('b'), track('c')]);
  const preview = h.runtime.snapshot().next;
  h.runtime.setMode(1);
  assert.equal(h.runtime.commit(preview), false, 'mode change must reject old gestures');
  assert.equal(h.runtime.snapshot().current.id, 'a');
  await h.runtime.shutdown();
});

test('clicking a duplicate queue entry keeps that position and its real neighbour', async () => {
  const h = runtimeHarness();
  const q = [track('a'), track('a'), track('b'), track('c')];
  await h.runtime.play(q[1], q, 1);
  const snap = h.runtime.snapshot();
  assert.equal(snap.currentIndex, 1);
  assert.equal(snap.previous.index, 0);
  assert.equal(snap.next.index, 2);
  h.runtime.skip(1);
  assert.equal(h.runtime.snapshot().currentIndex, 2);
  assert.equal(h.runtime.snapshot().current.id, 'b');
  await h.runtime.flush();
  await h.runtime.shutdown();
});

test('an error retry of a duplicate song keeps its exact queue position', async () => {
  const h = runtimeHarness();
  const q = [track('a'), track('a'), track('b')];
  await h.runtime.play(q[1], q, 1);
  await h.runtime.flush();
  h.engine.fail();
  assert.equal(h.runtime.snapshot().state.playing, false);
  assert.ok(h.runtime.snapshot().error);
  await h.runtime.toggle();
  await h.runtime.flush();
  assert.equal(h.runtime.snapshot().currentIndex, 1, 'retry must not fall back to the first duplicate');
  assert.equal(h.runtime.snapshot().current.id, 'a');
  await h.runtime.shutdown();
});

test('an old gesture target is rejected after external skips in the same queue', async () => {
  const h = runtimeHarness();
  await h.runtime.play(track('a'), [track('a'), track('b'), track('c'), track('d')]);
  const stale = h.runtime.snapshot().next;
  const beforeQueueVersion = h.runtime.snapshot().queueVersion;
  h.runtime.skip(1);
  h.runtime.skip(1);
  await h.runtime.flush();
  const before = h.runtime.snapshot();
  assert.equal(before.current.id, 'c');
  assert.equal(before.queueVersion, beforeQueueVersion, 'skips keep the same queue version');
  assert.equal(h.runtime.commit(stale), false);
  assert.equal(h.runtime.snapshot().current.id, 'c');
  assert.equal(h.runtime.snapshot().sequence, before.sequence);
  await h.runtime.shutdown();
});

test('a captured old-window target cannot commit the new occupant of that slot', async () => {
  const h = runtimeHarness();
  await h.runtime.play(track('a'), [track('a'), track('b'), track('c'), track('d')]);
  const capturedNext = h.runtime.snapshot().next;      // old window's next slot: b
  h.runtime.skip(1);                                    // external: current becomes b
  const newOccupant = h.runtime.snapshot().next;        // same slot in the new window: c
  assert.notEqual(capturedNext.key, newOccupant.key);
  assert.equal(h.runtime.commit(capturedNext), false);
  assert.equal(h.runtime.commit(newOccupant), true);
  assert.equal(h.runtime.snapshot().current.id, 'c');
  await h.runtime.flush();
  await h.runtime.shutdown();
});

test('a committed target becomes stale immediately so a duplicate settle cannot replay', async () => {
  const h = runtimeHarness();
  await h.runtime.play(track('a'), [track('a'), track('b'), track('c')]);
  const target = h.runtime.snapshot().next;
  assert.equal(h.runtime.commit(target), true);
  const after = h.runtime.snapshot();
  assert.equal(h.runtime.commit(target), false, 'same captured target must not commit twice');
  assert.equal(h.runtime.snapshot().sequence, after.sequence);
  await h.runtime.flush();
  await h.runtime.shutdown();
});

test('playlist and album click positions are forwarded through every onPlay callback', () => {
  const browser = fs.readFileSync(path.join(root, 'components/PersonalBrowser.ets'), 'utf8');
  assert.match(browser, /onPlay: \(track: Track, queue: Track\[\], index\?: number\) => void/);
  assert.match(browser, /this\.onPlay\(track, this\.shownTracks\(\), index\)/);
  const album = fs.readFileSync(path.join(root, 'components/AlbumDetailView.ets'), 'utf8');
  assert.match(album, /this\.onPlay\(track, this\.tracks, index\)/);
  const home = fs.readFileSync(path.join(root, 'components/LibraryHome.ets'), 'utf8');
  assert.match(home, /onPlay: \(track: Track, queue: Track\[\], index\?: number\) => void/);
  assert.match(home, /this\.onPlay\(item\.track, this\.featuredTracks, this\.featuredTracks\.indexOf\(item\.track\)\)/);
  const index = fs.readFileSync(path.join(root, 'pages/Index.ets'), 'utf8');
  assert.match(index, /onPlay: \(track: Track, tracks: Track\[\], index\?: number\)/);
  assert.match(index, /this\.start\(track, tracks, index === undefined \? -1 : index\)/);
});

test('the pager keeps a stable slot identity and captures the gesture target up front', () => {
  const pager = fs.readFileSync(path.join(root, 'components/PlayerPager.ets'), 'utf8');
  assert.match(pager, /@Observed\s+export class PlayerPageSlot/);
  assert.match(pager, /@ObjectLink slot: PlayerPageSlot/);
  assert.match(pager, /ForEach\(this\.slots,/);
  assert.match(pager, /\(slot: PlayerPageSlot\) => slot\.id\.toString\(\)/);
  assert.match(pager, /this\.gestureNext = next \? next\.target : undefined/);
  assert.match(pager, /this\.gesturePrev = previous \? previous\.target : undefined/);
  assert.match(pager, /this\.gestureWindow = this\.windowSignature\(\)/);
  assert.match(pager, /const target = direction > 0 \? this\.gestureNext : this\.gesturePrev/);
  assert.match(pager, /this\.windowSignature\(\) !== this\.gestureWindow/);
  assert.match(pager, /onCommit: \(target: QueueTarget\) => boolean/);
  // Recentre must ride the same update as the slot rotation.
  const windowChange = pager.slice(pager.indexOf('private onWindowChange()'), pager.indexOf('private onPanStart()'));
  assert.ok(windowChange.indexOf('this.rotateSlots(direction)') < windowChange.indexOf('this.pageOffset = 0'));
});

test('page rotation keeps the swiped-in target while moving it to the centre', () => {
  const paging = load('utils/PlaybackPaging');
  const q = [track('p'), track('c'), track('n'), track('n2'), track('p2')];
  const slots = [
    { id: 0, position: 0, target: paging.targetFor(q, 0, 1, 1) },
    { id: 1, position: 1, target: paging.targetFor(q, 1, 1, 1) },
    { id: 2, position: 2, target: paging.targetFor(q, 2, 1, 1) }
  ];
  const pages = [paging.targetFor(q, 1, 1, 2), paging.targetFor(q, 2, 1, 2), paging.targetFor(q, 3, 1, 2)];
  const plan = paging.planSlotRotation(slots, pages, 1);
  assert.equal(plan[2].position, 1, 'committed slot moves to the centre');
  assert.equal(plan[2].target.key, pages[1].key);
  assert.equal(plan[2].target.track.id, 'n');
  assert.equal(plan[1].position, 0, 'old current becomes the previous page');
  assert.equal(plan[1].target.key, pages[0].key);
  assert.equal(plan[1].target, pages[0], 'retained slots must receive the fresh target/generation');
  assert.equal(plan[2].target, pages[1]);
  assert.equal(plan[0].position, 2, 'old previous becomes the far page');
  assert.equal(plan[0].target.key, pages[2].key);

  const pagesPrev = [paging.targetFor(q, 4, 1, 2), paging.targetFor(q, 0, 1, 2), paging.targetFor(q, 1, 1, 2)];
  const planPrev = paging.planSlotRotation(slots, pagesPrev, -1);
  assert.equal(planPrev[0].position, 1, 'committed previous slot moves to the centre');
  assert.equal(planPrev[0].target.key, pagesPrev[1].key);
  assert.equal(planPrev[0].target.track.id, 'p');
  assert.equal(planPrev[1].position, 2);
  assert.equal(planPrev[2].position, 0);

  const auto = paging.planSlotRotation(slots, pages, 0);
  assert.equal(auto[2].position, 1, 'auto-advance follows the old next page');
  assert.equal(auto[2].target.key, pages[1].key);

  const jumpPages = [paging.targetFor(q, 3, 1, 2), paging.targetFor(q, 4, 1, 2), paging.targetFor(q, 0, 1, 2)];
  const jump = paging.planSlotRotation(slots, jumpPages, 0);
  assert.equal(jump[0].position, 0);
  assert.equal(jump[1].position, 1);
  assert.equal(jump[1].target.key, jumpPages[1].key, 'an unrelated external jump really changes the centre');
});

test('two-song queues rotate the committed slot even though both neighbours match', () => {
  const paging = load('utils/PlaybackPaging');
  const q = [track('x'), track('y')];
  const before = paging.buildQueueWindow(q, 0, 0, 2, 1);
  const slots = [
    { id: 0, position: 0, target: before.previous },
    { id: 1, position: 1, target: before.current },
    { id: 2, position: 2, target: before.next }
  ];
  assert.equal(before.previous.key, before.next.key, 'both neighbours are the same queue entry');
  const after = paging.buildQueueWindow(q, 1, 0, 2, 2);
  const plan = paging.planSlotRotation(slots, [after.previous, after.current, after.next], 1);
  assert.equal(plan.length, 3, 'still three rendered slots with unique slot ids');
  assert.equal(plan[2].position, 1);
  assert.equal(plan[2].target.key, after.current.key, 'the committed page keeps its song');
  assert.equal(plan[2].target.track.id, 'y');
  assert.equal(plan[1].position, 0);
  assert.equal(plan[0].position, 2);
});

test('the listening page no longer renders previous/next buttons', () => {
  const page = fs.readFileSync(path.join(root, 'components/PlayerSongPage.ets'), 'utf8');
  assert.doesNotMatch(page, /ic_previous|ic_next|onPrevious|onNext/);
  const pager = fs.readFileSync(path.join(root, 'components/PlayerPager.ets'), 'utf8');
  assert.doesNotMatch(pager, /onPrevious|onNext/);
});

function controlledPromise() {
  let resolve, reject; const promise = new Promise((a, b) => { resolve = a; reject = b; });
  return { promise, resolve, reject };
}
const emptyFavorites = () => ({ songs: [], albums: [], artists: [], warning: '' });

test('server favorites use encoded star/unstar endpoints and reject foreign tracks', async () => {
  const h = navHarness([]); await h.client.connect('https://music.example.com', 'user', 'pass');
  const item = h.client.trackFromMetadata({ id: 'song&2', title: 'song' });
  await h.client.setSongStar(item, true); await h.client.setSongStar(item, false);
  assert.equal(h.requests[1].pathname, '/rest/star.view');
  assert.equal(h.requests[2].pathname, '/rest/unstar.view');
  assert.equal(h.requests[1].searchParams.get('id'), 'song&2');
  assert.equal(h.requests[1].searchParams.has('p'), false);
  await assert.rejects(h.client.setSongStar({ ...item, id: 'remote:foreign:song&2' }, true));
  assert.equal(h.requests.length, 3);
});

test('favorite hearts load the server truth, optimistically update, deduplicate, and roll back failures', async () => {
  const { ServerFavorites } = load('services/ServerFavorites');
  const sync = new ServerFavorites(); const work = controlledPromise(); const calls = [];
  sync.bind({ async starred() { return emptyFavorites(); }, setSongStar(song, liked) { calls.push(liked); return work.promise; } });
  await sync.refresh(); const item = track('a'); const pending = sync.toggle(item);
  assert.deepEqual(sync.snapshot().ids, ['a']);
  assert.deepEqual(sync.snapshot().pending, ['a']);
  assert.equal(await sync.toggle(item), false);
  assert.deepEqual(calls, [true]);
  work.reject(new Error('network failed'));
  await assert.rejects(pending, /network failed/);
  assert.deepEqual(sync.snapshot().ids, []);
  assert.deepEqual(sync.snapshot().pending, []);
});

test('favorite account switches discard old reads and cannot let old writes unlock new writes', async () => {
  const { ServerFavorites } = load('services/ServerFavorites'); const sync = new ServerFavorites();
  const old = controlledPromise(); const current = controlledPromise();
  sync.bind({ async starred() { return emptyFavorites(); }, setSongStar() { return old.promise; } });
  await sync.refresh(); const first = sync.toggle(track('same-id'));
  sync.bind({ async starred() { return emptyFavorites(); }, setSongStar() { return current.promise; } });
  await sync.refresh(); const second = sync.toggle(track('same-id'));
  old.reject(new Error('old account')); assert.equal(await first, false);
  assert.deepEqual(sync.snapshot().pending, ['same-id']);
  assert.deepEqual(sync.snapshot().ids, ['same-id']);
  current.resolve(); assert.equal(await second, true);
  assert.deepEqual(sync.snapshot().pending, []);
  const late = controlledPromise();
  sync.bind({ starred: () => late.promise, async setSongStar() {} });
  const read = sync.refresh(); sync.bind(undefined);
  late.resolve({ ...emptyFavorites(), songs: [track('old')] }); await read;
  assert.deepEqual(sync.snapshot().ids, []);
});

test('a favorite refresh cannot overwrite an optimistic mutation already in flight', async () => {
  const { ServerFavorites } = load('services/ServerFavorites'); const sync = new ServerFavorites();
  const refresh = controlledPromise(); const mutation = controlledPromise(); let reads = 0;
  sync.bind({ starred() { return ++reads === 1 ? Promise.resolve(emptyFavorites()) : refresh.promise; }, setSongStar: () => mutation.promise });
  await sync.refresh(); const changing = sync.toggle(track('a')); const refreshing = sync.refresh();
  refresh.resolve(emptyFavorites()); await refreshing;
  assert.deepEqual(sync.snapshot().ids, ['a']);
  mutation.resolve(); await changing;
  assert.deepEqual(sync.snapshot().ids, ['a']);
});

function componentMethods(relative, names, globals = {}) {
  const source = fs.readFileSync(path.join(root, relative + '.ets'), 'utf8');
  const members = names.map(name => {
    const found = source.match(new RegExp('^  private (?:async )?' + name + '\\([\\s\\S]*?^  \\}', 'm'));
    assert.ok(found, name); return found[0];
  }).join('\n');
  const output = ts.transpileModule('class ComponentLogic {\n' + members + '\n}', {
    compilerOptions: { target: ts.ScriptTarget.ES2021 },
  }).outputText;
  return new Function(...Object.keys(globals), output + '\nreturn ComponentLogic;')(...Object.values(globals));
}

test('actual playlist picker callbacks preserve the new account lock, query, panel and error state', async () => {
  class Stale extends Error {}
  const Logic = componentMethods('pages/Index', ['resetPlaylistPicker', 'pickerAccountMatches', 'createPlaylistAndAdd', 'addCurrentToPlaylist'], { PersonalLibraryStale: Stale });
  for (const operation of ['createPlaylistAndAdd', 'addCurrentToPlaylist']) {
    for (const failOld of [true, false]) {
      const page = Object.assign(new Logic(), { connected: true, current: { remoteId: 'song' }, pickerSaving: false, pickerEpoch: 0,
        pickerMutationEpoch: 0, personalRevision: 0, showModePanel: true, playerPanel: 'playlist', queueVisible: true,
        notices: [], notify(value) { this.notices.push(value); }, errorText(error) { return error.message; } });
      const old = controlledPromise(); const active = controlledPromise(); let account = 'a'; let mutations = 0;
      page.personalSource = { snapshot: () => ({ connected: true, accountKey: account }),
        createPlaylist: () => account === 'a' ? old.promise : (mutations++, active.promise),
        addSongs: () => account === 'a' ? old.promise : (mutations++, active.promise) };
      const first = page[operation](operation === 'createPlaylistAndAdd' ? 'old' : { name: 'old' });
      page.resetPlaylistPicker(); account = 'b'; page.pickerQuery = 'new query';
      const second = page[operation](operation === 'createPlaylistAndAdd' ? 'new' : { name: 'new' });
      if (failOld) old.reject(new Stale('account changed')); else old.resolve({ name: 'old' });
      await first;
      assert.equal(page.pickerSaving, true, operation + ' must retain the new lock');
      assert.equal(page.pickerQuery, 'new query'); assert.equal(page.queueVisible, true); assert.deepEqual(page.notices, []);
      await page[operation](operation === 'createPlaylistAndAdd' ? 'duplicate' : { name: 'duplicate' });
      assert.equal(mutations, 1);
      active.resolve({ name: 'new' }); await second;
      assert.equal(page.pickerSaving, false); assert.equal(page.personalRevision, 1);
    }
  }
});

test('the LRC parser handles fractions, multiple timestamps, offsets, translations and plain text', () => {
  const { parseLrc, activeLyricIndex, parseStructured } = load('utils/LyricsUtils');
  const doc = parseLrc('[ar:Test]\n[offset:100]\n[00:01.5][00:03.25]First\n[00:01.500]Translation\n[00:02.005]Second', 'test');
  assert.equal(doc.synced, true);
  assert.deepEqual(doc.lines.map(line => line.time), [1400, 1905, 3150]);
  assert.equal(doc.lines[0].text, 'First\nTranslation');
  assert.equal(activeLyricIndex(doc, 0), -1); assert.equal(activeLyricIndex(doc, 1905), 1);
  assert.equal(activeLyricIndex(doc, 99999), 2);
  assert.equal(parseLrc('one\ntwo', 'test').synced, false);
  assert.equal(parseLrc('', 'test'), undefined);
  const structured = parseStructured({ synced: true, offset: 20, line: [{ start: 1000, value: 'one' }] }, 'server');
  assert.equal(structured.lines[0].time, 980);
  assert.equal(parseLrc('x'.repeat(128 * 1024 + 1), 'test'), undefined);
});

test('server lyrics use the structured endpoint and fall back to legacy without forwarding foreign tracks', async () => {
  const body = data => ({ responseCode: 200, result: JSON.stringify({ 'subsonic-response': { status: 'ok', ...data } }) });
  const h = navHarness([undefined, body({ lyricsList: { structuredLyrics: [{ synced: true, line: [{ start: 0, value: 'Line' }] }] } })]);
  await h.client.connect('https://music.example.com', 'user', 'pass');
  const song = h.client.trackFromMetadata({ id: 'a&b', title: 'Title', artist: 'Artist' });
  const lyrics = await h.client.lyrics(song);
  assert.equal(lyrics.structured[0].line[0].value, 'Line');
  assert.equal(h.requests[1].pathname, '/rest/getLyricsBySongId.view');
  assert.equal(h.requests[1].searchParams.get('id'), 'a&b');
  await assert.rejects(h.client.lyrics({ ...song, id: 'remote:other' }));
  const legacy = navHarness([undefined, body({}), body({ lyrics: { value: 'Plain text' } })]);
  await legacy.client.connect('https://music.example.com', 'user', 'pass');
  const result = await legacy.client.lyrics(legacy.client.trackFromMetadata({ id: 'x', title: 'A & B', artist: '歌手' }));
  assert.equal(result.text, 'Plain text');
  assert.equal(legacy.requests[2].searchParams.get('title'), 'A & B');
});

function lyricsHarness(options = {}) {
  const { LyricsService } = load('services/LyricsService', {
    '@kit.PerformanceAnalysisKit': { hilog: { info() {}, warn() {} } },
  });
  return { service: new LyricsService(options) };
}
const rememberedTrack = (id) => ({
  id: 'remote:https://music.example.com:alice:' + id, remoteId: id, title: 'Song ' + id,
  uri: 'https://music.example.com/stream?id=' + id, cover: 'https://music.example.com/cover?id=art-' + id,
});
const lyricSong = () => ({ ...rememberedTrack('lyric-song'), title: 'Test & Song', artist: 'Test Artist', album: 'Test Album', duration: 180000 });
const serverLyricsOptions = { serverEnabled: true };
const noServerLyrics = async () => ({ structured: [], text: '' });
const serverLrc = (text) => async () => ({ structured: [], text });
const serverStructured = { structured: [{ synced: true, line: [{ start: 0, value: 'First' }, { start: 3000, value: 'Second' }] }], text: '[00:00]Legacy' };

test('lyrics default to the server only and no stale setting can re-enable an outside source', async () => {
  const { defaultLyricsOptions, readLyricsOptions } = load('model/Lyrics');
  const options = defaultLyricsOptions();
  assert.deepEqual(options, { serverEnabled: true });
  assert.deepEqual(readLyricsOptions('broken'), options);
  assert.deepEqual(readLyricsOptions('{"serverEnabled":false}'), { serverEnabled: false });
  // Settings written by older builds cannot bring an external source back.
  assert.deepEqual(readLyricsOptions('{"lrclibEnabled":true,"ovhEnabled":true,"syncedBaseUrl":"https://x"}'), options);
  // "Server answered, but has no lyrics" is a normal empty result.
  const h = lyricsHarness();
  assert.equal(await h.service.load(lyricSong(), options, 'account', noServerLyrics), undefined);
  assert.match(h.service.message(), /没有提供这首歌词/);
});

test('the app ships no public lyric site, no external lyric endpoint and no source plumbing', () => {
  for (const file of ['services/LyricsService.ets', 'model/Lyrics.ets', 'pages/Index.ets', 'components/LyricsView.ets']) {
    const source = fs.readFileSync(path.join(root, file), 'utf8');
    assert.doesNotMatch(source, /lrclib|ovh|api\.lyrics/i,
      file + ' must not reference a public lyric site');
    assert.doesNotMatch(source, /syncedBaseUrl|plainBaseUrl|lyrics_advanced|revealAdvancedLyrics/,
      file + ' must not keep the removed external-source plumbing');
  }
  const service = fs.readFileSync(path.join(root, 'services/LyricsService.ets'), 'utf8');
  assert.doesNotMatch(service, /createHttp|@kit\.NetworkKit/, 'lyrics only come from the connected server');
  const page = fs.readFileSync(path.join(root, 'pages/Index.ets'), 'utf8');
  assert.match(page, /id\('lyrics-server-toggle'\)/);
  assert.match(page, /this\.setServerLyrics\(value\)/);
  assert.doesNotMatch(page, /lyrics-synced-url|lyrics-plain-url/);
});

test('startup always selects a random song and the switch only decides whether it plays', () => {
  const page = fs.readFileSync(path.join(root, 'pages/Index.ets'), 'utf8');
  assert.match(page, /id\('startup-autoplay-toggle'\)/);
  assert.match(page, /this\.setStartupAutoplay\(value\)/);
  assert.match(page, /read\(STARTUP_AUTOPLAY_KEY, 'true'\) !== 'false'/);
  assert.match(page, /write\(STARTUP_AUTOPLAY_KEY, enabled \? 'true' : 'false'\)/);
  assert.match(page, /await this\.loadInitialSongs\(client, generation\);\s*\n\s*await this\.startRandomPlayback\(client, generation\);/);
  assert.match(page, /if \(this\.current \|\| !this\.connected\) \{ return; \}/);
  assert.match(page, /if \(this\.startupAutoplay\) \{ this\.start\(tracks\[index\], tracks, index\); \}/);
  assert.match(page, /else \{ this\.player\.cue\(tracks\[index\], tracks, index\); \}/);
});

test('cue selects a song without starting audio and the first play starts it', async () => {
  const h = runtimeHarness();
  const queue = [track('a'), track('b'), track('c')];
  h.runtime.cue(queue[1], queue, 1);
  const snapshot = h.runtime.snapshot();
  assert.equal(snapshot.current.id, 'b');
  assert.equal(snapshot.state.playing, false);
  assert.equal(snapshot.state.loading, false);
  assert.equal(h.engine.current, undefined, 'cue must not touch the audio engine');
  assert.equal(h.support.begins.length, 0, 'no media session before the user plays');
  await h.runtime.resume();
  assert.equal(h.engine.current.id, 'b', 'the first play starts the selected song');
  assert.equal(h.runtime.snapshot().state.playing, true);
  await h.runtime.shutdown();
});

test('server lyrics prefer structured data, fall back to legacy text, and cache per account', async () => {
  const h = lyricsHarness();
  const result = await h.service.load(lyricSong(), serverLyricsOptions, 'account', async () => serverStructured);
  assert.equal(result.provider, 'Navidrome'); assert.equal(result.synced, true);
  assert.equal(result.lines[0].text, 'First'); assert.equal(result.lines[1].text, 'Second');
  const legacy = await lyricsHarness().service.load(lyricSong(), serverLyricsOptions, 'account', serverLrc('[00:00.00]A\n[00:02.00]B'));
  assert.equal(legacy.provider, 'Navidrome'); assert.equal(legacy.synced, true); assert.equal(legacy.lines[1].text, 'B');
  let calls = 0;
  const cached = lyricsHarness();
  const loader = async () => { calls++; return serverStructured; };
  await cached.service.load(lyricSong(), serverLyricsOptions, 'account', loader);
  await cached.service.load(lyricSong(), serverLyricsOptions, 'account', loader);
  assert.equal(calls, 1, 'a repeat open reuses the cached document');
  await cached.service.load(lyricSong(), serverLyricsOptions, 'other', loader);
  assert.equal(calls, 2, 'account namespaces never reuse another account lookup');
});

test('blank timed metadata is not accepted as real lyrics and radio never queries the server', async () => {
  const { parseLrc, parseStructured } = load('utils/LyricsUtils');
  assert.equal(parseLrc('[00:00]\n[00:01]', 'test'), undefined);
  assert.equal(parseStructured({ synced: true, line: [{ start: 0, value: '' }] }, 'test'), undefined);
  let calls = 0;
  const h = lyricsHarness();
  const radio = { ...lyricSong(), id: 'radio:station', remoteId: undefined };
  assert.equal(await h.service.load(radio, serverLyricsOptions, 'account', async () => { calls++; return { structured: [], text: '' }; }), undefined);
  assert.equal(calls, 0, 'a live station never triggers a lyrics lookup');
});

test('lyric cancellation settles a pending server lookup and cannot replace a new song', async () => {
  const pending = controlledPromise();
  const h = lyricsHarness();
  const first = h.service.load(lyricSong(), serverLyricsOptions, 'account', () => pending.promise);
  h.service.cancel();
  assert.equal(await first, undefined);
  const second = await h.service.load(lyricSong(), serverLyricsOptions, 'account', serverLrc('[00:00]Fresh'));
  pending.resolve({ structured: [], text: '[00:00]Stale' });
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(second.lines[0].text, 'Fresh', 'a stale resolution cannot overwrite the newer document');
});

test('server lyric lookups are bounded by a timeout and explained to the user', async () => {
  const h = lyricsHarness({ timeoutMs: 15 });
  const result = await h.service.load(lyricSong(), serverLyricsOptions, 'account', () => new Promise(() => {}));
  assert.equal(result, undefined);
  assert.equal(h.service.diagnostics()[0].status, 'timeout');
  assert.match(h.service.message(), /超时/);
});

test('server lyric failures are not negative-cached as if the song had no lyrics', async () => {
  let calls = 0;
  const h = lyricsHarness();
  const failing = async () => { calls++; throw Error('server down'); };
  assert.equal(await h.service.load(lyricSong(), serverLyricsOptions, 'account', failing), undefined);
  assert.equal(h.service.diagnostics()[0].status, 'server-error');
  assert.match(h.service.message(), /请求失败/);
  await h.service.load(lyricSong(), serverLyricsOptions, 'account', failing);
  assert.equal(calls, 2, 'a transient failure must not become a one-minute not-found cache');
  let empty = 0;
  const none = lyricsHarness();
  const loader = async () => { empty++; return { structured: [], text: '' }; };
  await none.service.load(lyricSong(), serverLyricsOptions, 'account', loader);
  await none.service.load(lyricSong(), serverLyricsOptions, 'account', loader);
  assert.equal(empty, 1, 'a real "no lyrics" answer is cached');
});

test('lyric follow highlights by playback time, pauses while browsing, and resumes without changing songs', () => {
  const { activeLyricIndex, parseLrc } = load('utils/LyricsUtils');
  const Logic = componentMethods('components/LyricsView', ['documentChanged', 'positionChanged', 'follow'],
    { activeLyricIndex, ScrollAlign: { CENTER: 0 } });
  const calls = [];
  const view = Object.assign(new Logic(), { lyrics: parseLrc('[00:00]One\n[00:02]Two\n[00:04]Three', 'test'),
    playbackPosition: 2500, active: -1, browsing: false, manualUntil: 0,
    scroller: { scrollToIndex(index) { calls.push(index); } } });
  view.documentChanged(); assert.equal(view.active, 1); assert.deepEqual(calls, [1]);
  view.manualUntil = Date.now() + 4000; view.browsing = true; view.playbackPosition = 4500;
  view.positionChanged(); assert.equal(view.active, 2); assert.deepEqual(calls, [1]);
  view.manualUntil = 0; view.positionChanged(); assert.deepEqual(calls, [1, 2]);
  assert.equal(view.browsing, false);
});


test('lyrics explain a disabled source instead of claiming nothing was found', async () => {
  const h = lyricsHarness();
  let calls = 0;
  await h.service.load(lyricSong(), { serverEnabled: false }, 'account', async () => { calls++; return { structured: [], text: '' }; });
  assert.match(h.service.message(), /歌词来源已关闭/);
  assert.equal(calls, 0, 'a disabled source never calls the server');
});

test('a server refresh started during a favorite write stays stale even if it arrives after success', async () => {
  const { ServerFavorites } = load('services/ServerFavorites'); const sync = new ServerFavorites();
  const refresh = controlledPromise(); const mutation = controlledPromise(); let reads = 0;
  sync.bind({ starred() { return ++reads === 1 ? Promise.resolve(emptyFavorites()) : refresh.promise; }, setSongStar: () => mutation.promise });
  await sync.refresh(); const changing = sync.toggle(track('a')); const refreshing = sync.refresh();
  mutation.resolve(); await changing;
  refresh.resolve(emptyFavorites()); await refreshing;
  assert.deepEqual(sync.snapshot().ids, ['a']);
});

test('lyric follow highlights by playback time, pauses while browsing, and resumes without changing songs', () => {
  const { activeLyricIndex, parseLrc } = load('utils/LyricsUtils');
  const Logic = componentMethods('components/LyricsView', ['documentChanged', 'positionChanged', 'follow'],
    { activeLyricIndex, ScrollAlign: { CENTER: 0 } });
  const calls = [];
  const view = Object.assign(new Logic(), { lyrics: parseLrc('[00:00]One\n[00:02]Two\n[00:04]Three', 'test'),
    playbackPosition: 2500, active: -1, browsing: false, manualUntil: 0,
    scroller: { scrollToIndex(index) { calls.push(index); } } });
  view.documentChanged(); assert.equal(view.active, 1); assert.deepEqual(calls, [1]);
  view.manualUntil = Date.now() + 4000; view.browsing = true; view.playbackPosition = 4500;
  view.positionChanged(); assert.equal(view.active, 2); assert.deepEqual(calls, [1]);
  view.manualUntil = 0; view.positionChanged(); assert.deepEqual(calls, [1, 2]);
  assert.equal(view.browsing, false);
});

test('mid-play buffering shows the loading spinner instead of the pause glyph', async () => {
  const { engine, players } = playerHarness();
  const states = [];
  engine.onChange = (state) => states.push(state);
  await engine.play(track('a'));
  await players[0].emit('initialized');
  assert.equal(states.at(-1).playing, true);
  assert.equal(states.at(-1).loading, false);

  players[0].buffering(1);
  assert.equal(states.at(-1).playing, true);
  assert.equal(states.at(-1).loading, true, 'buffer stall shows the spinner');

  players[0].time(12000);
  assert.equal(states.at(-1).loading, true, 'a queued timeUpdate cannot clear the spinner');

  await players[0].emit('paused');
  assert.equal(states.at(-1).playing, true, 'AVPlayer auto-pausing for the buffer is not a user pause');
  assert.equal(states.at(-1).loading, true);

  await players[0].emit('playing');
  assert.equal(states.at(-1).loading, true);

  players[0].buffering(2);
  assert.equal(states.at(-1).playing, true);
  assert.equal(states.at(-1).loading, false, 'buffer end restores the pause glyph');
  await engine.release();
});

test('buffering while the user has paused does not show loading', async () => {
  const { engine, players } = playerHarness();
  const states = [];
  engine.onChange = (state) => states.push(state);
  await engine.play(track('a'));
  await players[0].emit('initialized');
  await engine.pause();
  assert.equal(states.at(-1).playing, false);
  assert.equal(states.at(-1).loading, false);

  players[0].buffering(1);
  assert.equal(states.at(-1).playing, false, 'a paused user stays paused');
  assert.equal(states.at(-1).loading, false, 'background buffering is not a loading state');
  await engine.release();
});

// ---------------------------------------------------------------------------
// Player backdrop: colour maths, cover colour service, and fade transitions.
// ---------------------------------------------------------------------------

const cover = load('utils/CoverColorUtils');
const coverTheme = load('theme/MusicTheme');
const backdropModel = load('model/PlayerBackdrop');

function solidPixels(r, g, b, alpha = 255, edge = 64) {
  const data = new Uint8Array(edge * edge * 4);
  for (let i = 0; i < edge * edge; i++) {
    data[i * 4] = r; data[i * 4 + 1] = g; data[i * 4 + 2] = b; data[i * 4 + 3] = alpha;
  }
  return data;
}

test('cover colour sampling is deterministic for primary, neutral and transparent pixels', () => {
  const cases = [
    [[255, 0, 0], 255, 0, 0],
    [[0, 255, 0], 0, 255, 0],
    [[0, 0, 255], 0, 0, 255],
    [[0, 0, 0], 0, 0, 0],
    [[255, 255, 255], 255, 255, 255],
    [[128, 128, 128], 128, 128, 128],
  ];
  for (const [rgb, r, g, b] of cases) {
    const color = cover.representativeColor(solidPixels(rgb[0], rgb[1], rgb[2]));
    assert.equal(color.r, r); assert.equal(color.g, g); assert.equal(color.b, b);
  }
  assert.equal(cover.representativeColor(solidPixels(255, 0, 0, 0)), undefined, 'fully transparent input has no colour');
  assert.equal(cover.representativeColor(new Uint8Array(3)), undefined);
  assert.equal(cover.representativeColor(new Uint8Array(0)), undefined);
  // Malformed trailing bytes must not throw.
  const trailing = new Uint8Array(solidPixels(10, 20, 30).length + 3);
  trailing.set(solidPixels(10, 20, 30));
  const malformed = cover.representativeColor(trailing);
  assert.equal(malformed.r, 10);
});

test('cover colour prefers the dominant colour cluster and down-weights white frames', () => {
  const data = new Uint8Array(10 * 10 * 4);
  for (let i = 0; i < 100; i++) {
    const blue = i < 70;
    data[i * 4] = blue ? 20 : 240;
    data[i * 4 + 1] = blue ? 60 : 240;
    data[i * 4 + 2] = blue ? 220 : 240;
    data[i * 4 + 3] = 255;
  }
  const color = cover.representativeColor(data);
  assert.ok(color.b > color.r && color.b > color.g, 'dominant blue wins over the minority field');

  // A mostly-white frame with only a small red centre still reduces the white
  // weight, so a 40/60 split must choose red rather than the simple average.
  const framed = new Uint8Array(10 * 10 * 4);
  for (let i = 0; i < 100; i++) {
    const red = i >= 40;
    framed[i * 4] = red ? 220 : 250;
    framed[i * 4 + 1] = red ? 20 : 250;
    framed[i * 4 + 2] = red ? 20 : 250;
    framed[i * 4 + 3] = 255;
  }
  const centre = cover.representativeColor(framed);
  assert.ok(centre.r > centre.g * 3, 'red centre beats the white frame');
});

test('backdrop shades keep hue, clamp lightness and stay deterministic', () => {
  const red = new cover.RgbColor(255, 0, 0);
  for (const day of [false, true]) {
    const first = cover.shadesFor(red, day);
    const second = cover.shadesFor(red, day);
    assert.equal(first.signature(), second.signature(), 'same input must produce the same shades');
    const top = cover.rgbToHsl(cover.hexToRgb(first.top));
    const middle = cover.rgbToHsl(cover.hexToRgb(first.middle));
    const bottom = cover.rgbToHsl(cover.hexToRgb(first.bottom));
    const minHue = Math.min(top.h, middle.h, bottom.h);
    const maxHue = Math.max(top.h, middle.h, bottom.h);
    assert.ok(maxHue - minHue <= 4 || maxHue - minHue >= 356, 'hue is preserved');
    if (day) {
      assert.ok(top.l >= 0.72 && top.l <= 0.98, 'day top is a pale tint');
      assert.ok(top.s <= 0.59, 'day saturation is limited');
      assert.ok(bottom.l >= top.l, 'day gradient gets lighter towards the bottom');
    } else {
      assert.ok(top.l >= 0.08 && top.l <= 0.26, 'night top stays dark');
      assert.ok(top.s <= 0.56, 'night saturation is limited');
      assert.ok(bottom.l <= top.l, 'night gradient gets darker towards the bottom');
    }
  }
});

test('grey covers fall back to a neutral cool grey instead of a random hue', () => {
  const grey = cover.representativeColor(solidPixels(128, 128, 128));
  assert.equal(grey.r, grey.g);
  assert.equal(grey.g, grey.b);
  for (const day of [false, true]) {
    const shades = cover.shadesFor(grey, day);
    for (const value of [shades.top, shades.middle, shades.bottom]) {
      const hsl = cover.rgbToHsl(cover.hexToRgb(value));
      assert.ok(hsl.s <= 0.14, 'neutral cover keeps saturation very low');
    }
  }
});

test('playback palette meets contrast targets on the worst gradient stop', () => {
  const seeds = [
    new cover.RgbColor(255, 0, 0), new cover.RgbColor(0, 255, 0), new cover.RgbColor(0, 0, 255),
    new cover.RgbColor(128, 128, 128), new cover.RgbColor(255, 255, 255), new cover.RgbColor(0, 0, 0),
    new cover.RgbColor(240, 220, 40),
  ];
  for (const day of [false, true]) {
    const base = coverTheme.paletteFor(day);
    for (const seed of seeds) {
      const shades = cover.shadesFor(seed, day);
      const palette = cover.playbackPalette(base, shades, day);
      const worst = cover.hexToRgb(shades.top);
      const targets = [['textPrimary', 7], ['textSecondary', 4.5], ['textTertiary', 4.5], ['textMuted', 4.5], ['accent', 4.5]];
      for (const [key, minimum] of targets) {
        const ratio = cover.contrastRatio(cover.hexToRgb(palette[key]), worst);
        assert.ok(ratio >= minimum, `${day ? 'day' : 'night'} ${key} contrast ${ratio.toFixed(2)} < ${minimum}`);
      }
      // Controls use the primary icon colour; require at least 3:1.
      assert.ok(cover.contrastRatio(cover.hexToRgb(palette.textSecondary), worst) >= 3);
    }
  }
});

test('the app palette is tinted while the theme base palette is not', () => {
  const base = coverTheme.paletteFor(true);
  assert.equal(base.tinted, false);
  const shades = cover.shadesFor(new cover.RgbColor(255, 0, 0), true);
  const app = cover.appPalette(base, shades, true);
  assert.equal(app.tinted, true, 'the published palette is marked so its watcher does not loop');
  assert.equal(app.background, shades.top, 'all page backgrounds use the strongest tint');
  assert.equal(app.textPrimary, cover.ensureReadable(base.textPrimary, cover.hexToRgb(shades.top), true, 7.0));
  assert.ok(cover.contrastRatio(cover.hexToRgb(app.textTertiary), cover.hexToRgb(app.background)) >= 4.5);
  assert.ok(cover.contrastRatio(cover.hexToRgb(app.textSecondary), cover.hexToRgb(app.background)) >= 6.0);
  assert.equal(cover.clonePalette(app).tinted, true);
  // Night glass cards are lighter than the page; the muted text must still be
  // readable on the lightest card.
  const nightBase = coverTheme.paletteFor(false);
  const nightShades = cover.shadesFor(new cover.RgbColor(255, 0, 0), false);
  const nightApp = cover.appPalette(nightBase, nightShades, false);
  const card = cover.hexToRgb(nightApp.glassSelected);
  assert.ok(cover.contrastRatio(cover.hexToRgb(nightApp.textMuted), card) >= 4.5);
  assert.ok(cover.contrastRatio(cover.hexToRgb(nightApp.textSecondary), card) >= 6.0);
  assert.notEqual(nightApp.glassSurface, nightBase.surface, 'cards use the album tint');
  // Buttons, chips and search fields follow the cover too, not only the cards,
  // while the lift levels keep them distinguishable from each other.
  assert.notEqual(app.surfaceInput, base.surfaceInput, 'search fields use the album tint');
  assert.notEqual(app.surfaceRaised, base.surfaceRaised, 'secondary buttons use the album tint');
  assert.notEqual(app.primary, base.primary, 'prominent buttons use the album tint');
  assert.notEqual(app.gradientStart, base.gradientStart, 'gradient buttons use the album tint');
  assert.notEqual(app.surfaceInput, app.surfaceRaised, 'input and raised surfaces stay distinguishable');
  assert.notEqual(app.surface, app.surfaceRaised, 'cards and raised buttons stay distinguishable');
});

test('tinted buttons keep readable labels and accents on every cover', () => {
  const seeds = [
    new cover.RgbColor(255, 0, 0), new cover.RgbColor(0, 255, 0), new cover.RgbColor(0, 0, 255),
    new cover.RgbColor(240, 220, 40), new cover.RgbColor(128, 128, 128),
    new cover.RgbColor(255, 255, 255), new cover.RgbColor(0, 0, 0),
  ];
  for (const day of [false, true]) {
    const base = coverTheme.paletteFor(day);
    for (const seed of seeds) {
      const tinted = cover.appPalette(base, cover.shadesFor(seed, day), day);
      const label = cover.contrastRatio(cover.hexToRgb(tinted.onPrimary), cover.hexToRgb(tinted.primary));
      assert.ok(label >= 4.5, `${day ? 'day' : 'night'} primary label contrast ${label.toFixed(2)}`);
      const gradient = cover.contrastRatio(cover.hexToRgb(tinted.onGradient), cover.hexToRgb(tinted.gradientStart));
      assert.ok(gradient >= 4.5, `${day ? 'day' : 'night'} gradient label contrast ${gradient.toFixed(2)}`);
      const accent = cover.contrastRatio(cover.hexToRgb(tinted.accent), cover.hexToRgb(tinted.surfaceRaised));
      assert.ok(accent >= 4.5, `${day ? 'day' : 'night'} accent on raised surfaces ${accent.toFixed(2)}`);
      const placeholder = cover.contrastRatio(cover.hexToRgb(tinted.placeholder), cover.hexToRgb(tinted.surfaceInput));
      assert.ok(placeholder >= 4.5, `${day ? 'day' : 'night'} placeholder on inputs ${placeholder.toFixed(2)}`);
    }
  }
});

test('ensureReadable corrects both directions and keeps ratios finite', () => {
  const black = new cover.RgbColor(0, 0, 0);
  const white = new cover.RgbColor(255, 255, 255);
  const darkReadable = cover.ensureReadable('#777777', black, false, 4.5);
  assert.ok(cover.contrastRatio(cover.hexToRgb(darkReadable), black) >= 4.5);
  const lightReadable = cover.ensureReadable('#AAAAAA', white, true, 4.5);
  assert.ok(cover.contrastRatio(cover.hexToRgb(lightReadable), white) >= 4.5);
  assert.equal(cover.hexToRgb('#123456').r, 0x12);
  assert.equal(cover.rgbToHex(new cover.RgbColor(18, 52, 86)), '#123456');
  assert.ok(Number.isFinite(cover.relativeLuminance(new cover.RgbColor(1, 2, 3))));
  assert.equal(cover.contrastRatio(white, black), 21);
});

test('small cover URLs reuse the authenticated query and reject local resources', () => {
  const original = 'https://music.example.com/rest/getCoverArt.view?u=user&t=abc&s=salt&id=42&size=600';
  const small = cover.smallCoverUrl(original, 96);
  const parsed = new URL(small);
  assert.equal(parsed.searchParams.get('size'), '96');
  assert.equal(parsed.searchParams.get('t'), 'abc');
  assert.equal(parsed.searchParams.get('id'), '42');
  assert.equal(cover.smallCoverUrl(original, 1).includes('size=32'), true, 'size is clamped');
  assert.equal(cover.smallCoverUrl('app.media.cover', 96), '');
  assert.equal(cover.smallCoverUrl('file:///data/cover.png', 96), '');
  assert.equal(cover.smallCoverUrl('', 96), '');
});

test('cover identity is account scoped, artwork first, and ignores URL size changes', () => {
  const scope = 'https://music.example.com|user';
  const base = 'https://music.example.com/rest/getCoverArt.view?id=7&size=600&t=abc';
  const id = cover.coverIdentity(scope, base, '7', 'album-1', 'track-1');
  assert.equal(id, cover.coverIdentity(scope, base.replace('size=600', 'size=96'), '7', 'album-1', 'track-1'));
  assert.equal(id, cover.coverIdentity(scope, base, '7', 'album-1', 'track-2'), 'same album artwork is not re-fetched');
  assert.notEqual(cover.coverIdentity(scope, base, '8'), id);
  assert.notEqual(cover.coverIdentity('https://other|user', base, '7'), id, 'accounts are isolated');
  assert.equal(cover.coverIdentity(scope, base, undefined, undefined, 'track-1'), scope + '|track:track-1');
  assert.equal(cover.coverIdentity('', base, '7'), '');
  assert.equal(cover.coverIdentity(scope, 'app.media.cover', '7'), '');
  assert.equal(cover.coverIdentity(scope, base, '7').includes('abc'), false, 'auth params never enter the key');
});

function coverColorHarness() {
  const requests = [];
  const released = { http: 0, pixels: 0, sources: 0 };
  const colors = new Map();
  const { CoverColorService } = load('services/CoverColorService', {
    '@kit.NetworkKit': { http: {
      RequestMethod: { GET: 'GET' }, HttpDataType: { ARRAY_BUFFER: 'ARRAY_BUFFER' },
      createHttp: () => {
        const entry = { url: '', options: null, resolve: null, reject: null, destroyed: false };
        requests.push(entry);
        return {
          request(url, options) {
            entry.url = url; entry.options = options;
            return new Promise((resolve, reject) => { entry.resolve = resolve; entry.reject = reject; });
          },
          destroy() {
            if (!entry.destroyed) { entry.destroyed = true; released.http++; }
          }
        };
      }
    } },
    '@kit.ImageKit': { image: {
      PixelMapFormat: { RGBA_8888: 3, BGRA_8888: 4 },
      createImageSource: (buffer) => {
        const color = colors.get(buffer) || [0, 0, 0, 255];
        return {
          createPixelMap: async () => ({
            getImageInfo: async () => ({ pixelFormat: 3, size: { width: 64, height: 64 } }),
            getPixelBytesNumber: () => 64 * 64 * 4,
            readPixelsToBuffer: async (dst) => {
              const data = new Uint8Array(dst);
              for (let i = 0; i < data.length; i += 4) {
                data[i] = color[0]; data[i + 1] = color[1]; data[i + 2] = color[2]; data[i + 3] = color[3];
              }
            },
            release: async () => { released.pixels++; }
          }),
          release: async () => { released.sources++; }
        };
      }
    } },
    '@kit.PerformanceAnalysisKit': { hilog: { warn: () => {} } },
    '@kit.BasicServicesKit': { BusinessError: class extends Error {} },
  });
  const service = new CoverColorService();
  function respond(index, color) {
    const entry = requests[index];
    const buffer = new ArrayBuffer(8);
    colors.set(buffer, color);
    entry.resolve({ responseCode: 200, result: buffer });
  }
  function respondStatus(index, code) {
    requests[index].resolve({ responseCode: code, result: new ArrayBuffer(8) });
  }
  return { service, requests, released, respond, respondStatus };
}

async function flushCover() {
  for (let i = 0; i < 4; i++) { await new Promise((resolve) => setImmediate(resolve)); }
}

test('cover colour service requests a tiny authenticated cover once and caches the seed', async () => {
  const harness = coverColorHarness();
  harness.service.bindScope('https://music.example.com|user');
  const url = 'https://music.example.com/rest/getCoverArt.view?u=user&t=token&s=salt&id=7&size=600';
  const results = [];
  harness.service.request('scope|cover:7', url, (color) => results.push(color));
  assert.equal(harness.requests.length, 1);
  assert.equal(new URL(harness.requests[0].url).searchParams.get('size'), '96');
  assert.equal(new URL(harness.requests[0].url).searchParams.get('t'), 'token');
  assert.equal(harness.requests[0].options.maxLimit, 512 * 1024);
  assert.equal(harness.requests[0].options.usingCache, false);
  harness.respond(0, [200, 40, 30, 255]);
  await flushCover();
  assert.equal(results.length, 1);
  assert.equal(results[0].r, 200);
  assert.equal(results[0].g, 40);
  assert.equal(results[0].b, 30);
  assert.equal(harness.released.http, 1);
  assert.equal(harness.released.pixels, 1);
  assert.equal(harness.released.sources, 1);

  harness.service.request('scope|cover:7', url, (color) => results.push(color));
  assert.equal(harness.requests.length, 1, 'cache hit must not download the cover again');
  assert.equal(results.length, 2);
  assert.equal(results[1].r, 200);
});

test('cover colour cache is account isolated and bounded by an LRU limit', async () => {
  const harness = coverColorHarness();
  harness.service.bindScope('account-a');
  harness.service.request('account-a|cover:7', 'https://a/cover?size=600&id=7', () => {});
  harness.respond(0, [10, 20, 30, 255]);
  await flushCover();
  assert.equal(harness.service.cacheSize(), 1);
  harness.service.bindScope('account-b');
  assert.equal(harness.service.cacheSize(), 0, 'switching accounts drops the old cache');
  harness.service.request('account-b|cover:7', 'https://b/cover?size=600&id=7', () => {});
  assert.equal(harness.requests.length, 2, 'same coverArtId is fetched again for another account');
  harness.respond(1, [40, 50, 60, 255]);
  await flushCover();

  for (let i = 0; i < 80; i++) {
    const key = 100 + i;
    harness.service.request('account-b|cover:' + key, 'https://b/cover?size=600&id=' + key, () => {});
    harness.respond(harness.requests.length - 1, [i, 0, 0, 255]);
    await flushCover();
  }
  assert.equal(harness.service.cacheSize(), 80, 'LRU stays bounded');
  const before = harness.requests.length;
  harness.service.request('account-b|cover:7', 'https://b/cover?size=600&id=7', () => {});
  assert.equal(harness.requests.length, before + 1, 'the evicted entry is fetched again');
  harness.respond(harness.requests.length - 1, [1, 2, 3, 255]);
  await flushCover();
});

test('a late colour result cannot overwrite the newest request', async () => {
  const harness = coverColorHarness();
  const results = [];
  harness.service.request('a|cover:1', 'https://x/cover?size=600&id=1', (color) => results.push(color));
  harness.service.request('a|cover:2', 'https://x/cover?size=600&id=2', (color) => results.push(color));
  assert.equal(harness.requests.length, 2);
  assert.equal(harness.requests[0].destroyed, true, 'the older request is cancelled');
  harness.respond(1, [0, 255, 0, 255]);
  await flushCover();
  assert.equal(results.length, 1);
  assert.equal(results[0].g, 255);
  harness.respond(0, [255, 0, 0, 255]);
  await flushCover();
  assert.equal(results.length, 1, 'A finishing late is ignored');
  assert.equal(results[0].g, 255);
});

test('A to B to A keeps only the newest A and drops the stale B', async () => {
  const harness = coverColorHarness();
  const results = [];
  harness.service.request('a|cover:1', 'https://x/cover?size=600&id=1', (color) => results.push(color));
  harness.service.request('a|cover:2', 'https://x/cover?size=600&id=2', (color) => results.push(color));
  harness.service.request('a|cover:1', 'https://x/cover?size=600&id=1', (color) => results.push(color));
  assert.equal(harness.requests.length, 3);
  harness.respond(2, [0, 0, 255, 255]);
  await flushCover();
  assert.equal(results.length, 1);
  assert.equal(results[0].b, 255);
  harness.respond(1, [0, 255, 0, 255]);
  harness.respond(0, [255, 0, 0, 255]);
  await flushCover();
  assert.equal(results.length, 1, 'only the newest A is applied');
  assert.equal(results[0].b, 255);
});

test('concurrent requests for the same cover merge into one download', async () => {
  const harness = coverColorHarness();
  let firstCalls = 0;
  let secondCalls = 0;
  harness.service.request('a|cover:1', 'https://x/cover?size=600&id=1', () => { firstCalls++; });
  harness.service.request('a|cover:1', 'https://x/cover?size=600&id=1', () => { secondCalls++; });
  assert.equal(harness.requests.length, 1);
  harness.respond(0, [1, 2, 3, 255]);
  await flushCover();
  assert.equal(firstCalls, 0);
  assert.equal(secondCalls, 1, 'the newest listener receives the merged result');
});

test('cancel, failure and unmount drop callbacks and still release resources', async () => {
  const harness = coverColorHarness();
  const results = [];
  harness.service.request('a|cover:1', 'https://x/cover?size=600&id=1', (color) => results.push(color));
  harness.service.cancel();
  harness.respond(0, [255, 0, 0, 255]);
  await flushCover();
  assert.equal(results.length, 0, 'a cancelled request never writes state');
  assert.equal(harness.released.http, 1);

  harness.service.request('a|cover:2', 'https://x/cover?size=600&id=2', (color) => results.push(color));
  assert.equal(harness.requests.length, 2, 'a new request is not blocked by the cancelled one');
  harness.respondStatus(1, 500);
  await flushCover();
  assert.equal(results.length, 1);
  assert.equal(results[0], undefined, 'HTTP failure settles to the neutral fallback');
  assert.equal(harness.released.http, 2);

  harness.service.request('a|cover:3', 'https://x/cover?size=600&id=3', (color) => results.push(color));
  harness.service.clear();
  harness.respond(harness.requests.length - 1, [9, 9, 9, 255]);
  await flushCover();
  assert.equal(results.length, 1, 'clear() invalidates an in-flight result');
  assert.equal(harness.service.cacheSize(), 0);
});

test('backdrop fade keeps one incoming layer and rejects stale finishes', () => {
  const { BackdropShades, BackdropTransition } = backdropModel;
  const fade = new BackdropTransition();
  const a = new BackdropShades('#111111', '#222222', '#333333');
  const b = new BackdropShades('#444444', '#555555', '#666666');
  const c = new BackdropShades('#777777', '#888888', '#999999');
  assert.equal(fade.begin(a, a, a, 0).animate, false, 'identical target does not animate');
  const first = fade.begin(b, a, a, 0);
  assert.equal(first.animate, true);
  assert.equal(first.continuing, false);
  assert.equal(fade.finish(first.version - 1), false, 'stale finish is rejected');
  const second = fade.begin(c, b, a, 0.4);
  assert.equal(second.animate, true);
  assert.equal(second.continuing, true, 'mid-fade target reuses the layer');
  assert.equal(fade.finish(first.version), false, 'old animation cannot commit');
  assert.equal(fade.finish(second.version), true);
});

test('cover colour timeout rejection settles to the neutral fallback', async () => {
  const harness = coverColorHarness();
  const results = [];
  harness.service.request('a|cover:9', 'https://x/cover?size=600&id=9', (color) => results.push(color));
  assert.ok(harness.requests[0].options.connectTimeout <= 5000);
  assert.ok(harness.requests[0].options.readTimeout <= 5000);
  harness.requests[0].reject(new Error('read timeout'));
  await flushCover();
  assert.equal(results.length, 1);
  assert.equal(results[0], undefined);
  assert.equal(harness.released.http, 1);
});

test('switching day and night re-derives shades without mutating the cached seed', () => {
  const seed = new cover.RgbColor(200, 10, 10);
  const before = JSON.stringify(seed);
  const night = cover.shadesFor(seed, false);
  const day = cover.shadesFor(seed, true);
  assert.notEqual(night.signature(), day.signature());
  assert.equal(JSON.stringify(seed), before);
  assert.equal(cover.shadesFor(seed, false).signature(), night.signature());
});

// ---------------------------------------------------------------------------
// Buffered progress: CACHED_DURATION -> endpoint -> remaining ahead.
// ---------------------------------------------------------------------------

const bufferUtils = load('utils/BufferedProgress');

test('CACHED_DURATION is converted from a remaining duration to an endpoint', () => {
  // SDK: "Estimated duration, in ms, that the buffered data can be played."
  // At position 4000 a report of 12000 covers up to 16000.
  assert.equal(bufferUtils.bufferEndpoint(0, 12000, 180000), 12000);
  assert.equal(bufferUtils.bufferEndpoint(4000, 12000, 180000), 16000);
  assert.equal(bufferUtils.bufferedAhead(16000, 12000, 180000), 4000);
  assert.equal(bufferUtils.bufferedAhead(12000, 12000, 180000), 0);
  assert.equal(bufferUtils.bufferedAhead(undefined, 12000, 180000), undefined);
  assert.equal(bufferUtils.bufferFraction(90000, 180000), 0.5);
});

test('buffer helpers reject non-finite values and clamp at the song end', () => {
  for (const value of [NaN, Infinity, -Infinity, -1]) {
    assert.equal(bufferUtils.bufferEndpoint(1000, value, 180000), undefined);
  }
  assert.equal(bufferUtils.bufferEndpoint(-1, 5000, 180000), undefined);
  assert.equal(bufferUtils.bufferEndpoint(200000, 5000, 180000), undefined, 'position past the song is invalid');
  assert.equal(bufferUtils.bufferEndpoint(170000, 60000, 180000), 180000, 'the endpoint never exceeds duration');
  assert.equal(bufferUtils.bufferedAhead(1000, NaN, 180000), undefined);
  assert.equal(bufferUtils.bufferedAhead(1000, 1000, 180000), 0);
  assert.equal(bufferUtils.measuredAhead(12000, 4000, 180000), 8000);
  assert.equal(bufferUtils.measuredAhead(4000, 12000, 180000), 0, 'a measured endpoint the position passed is an empty buffer');
  assert.equal(bufferUtils.measuredAhead(undefined, 12000, 180000), undefined);
  assert.equal(bufferUtils.measuredAhead(900000, 0, 180000), 180000, 'measured ahead never exceeds the duration');
  assert.equal(bufferUtils.measuredAhead(12000, NaN, 180000), undefined);
  assert.equal(bufferUtils.bufferFraction(90000, 0), 0, 'unknown duration has no fake proportion');
  assert.equal(bufferUtils.bufferFraction(90000, NaN), 0);
  assert.equal(bufferUtils.bufferEndpoint(5000, 4000, 0), 9000, 'unknown duration still allows a text-only value');
});

async function bufferedPlayingHarness(options = {}) {
  const harness = playerHarness(options);
  const states = [];
  harness.engine.onChange = (state) => states.push(state);
  await harness.engine.play(track('a'));
  await harness.players[0].emit('initialized');
  return { ...harness, states };
}

test('player reduces the remaining buffer as the real position advances', async () => {
  const h = await bufferedPlayingHarness();
  assert.equal(h.states.at(-1).bufferedAhead, undefined, 'no report means unknown');
  h.players[0].buffering(4, 12000);
  h.players[0].time(4000);
  assert.equal(h.states.at(-1).bufferedAhead, 8000);
  h.players[0].buffering(4, 12000);
  h.players[0].time(12000);
  assert.equal(h.states.at(-1).bufferedAhead, 4000);
  await h.engine.release();
});

test('player keeps a valid zero and ignores invalid CACHED_DURATION values', async () => {
  const unknown = await bufferedPlayingHarness();
  for (const value of [NaN, Infinity, -1]) { unknown.players[0].buffering(4, value); }
  unknown.players[0].time(1000);
  assert.equal(unknown.states.at(-1).bufferedAhead, undefined);
  await unknown.engine.release();

  const empty = await bufferedPlayingHarness();
  empty.players[0].time(5000);
  empty.players[0].buffering(4, 0);
  empty.players[0].time(5000);
  assert.equal(empty.states.at(-1).bufferedAhead, 0, 'zero is valid, not unknown');
  await empty.engine.release();
});

test('the player asks AVPlayer for the maximum pre-download buffer', async () => {
  const h = await bufferedPlayingHarness();
  assert.equal(h.players[0].playbackStrategy.preferredBufferDuration, 20,
    'the maximum buffer keeps the player reading ahead of its 480KB water line');
  await h.engine.release();
});

test('a rejected playback strategy never blocks preparation', async () => {
  const h = await bufferedPlayingHarness({ failPlaybackStrategy: true });
  assert.equal(h.states.at(-1).playing, true);
  assert.equal(h.states.at(-1).loading, false);
  await h.engine.release();
});

test('loaded time ranges are the authoritative buffer and outrank the estimate', async () => {
  const h = await bufferedPlayingHarness({ loadedRanges: () => [{ min: 0, max: 60000 }] });
  const buffers = [];
  h.engine.onBufferChange = (state) => buffers.push(state);
  h.players[0].time(10000);
  await new Promise((resolve) => setTimeout(resolve, 230));
  assert.equal(buffers.at(-1).bufferedAhead, 50000, 'the measured range sets the endpoint');
  h.players[0].buffering(4, 12000);
  h.players[0].time(20000);
  await new Promise((resolve) => setTimeout(resolve, 30));
  assert.equal(h.states.at(-1).bufferedAhead, 40000, 'the estimate cannot override a fresh measurement');
  await h.engine.release();
});

test('a measured endpoint behind the position is an empty buffer, not unknown', async () => {
  const h = await bufferedPlayingHarness({ loadedRanges: () => [{ min: 0, max: 60000 }] });
  const buffers = [];
  h.engine.onBufferChange = (state) => buffers.push(state);
  h.players[0].time(10000);
  await new Promise((resolve) => setTimeout(resolve, 230));
  assert.equal(buffers.at(-1).bufferedAhead, 50000);
  h.players[0].time(70000);
  assert.equal(h.states.at(-1).bufferedAhead, 0, 'the measured data ahead is genuinely empty');
  await h.engine.release();
});

test('a player without loaded ranges falls back to the CACHED_DURATION estimate', async () => {
  const h = await bufferedPlayingHarness({ failLoadedRanges: true });
  h.players[0].buffering(4, 12000);
  h.players[0].time(3000);
  assert.equal(h.states.at(-1).bufferedAhead, 9000);
  await h.engine.release();
});

test('BUFFERING_PERCENT is published only while a stall is refilling', async () => {
  const h = await bufferedPlayingHarness();
  const buffers = [];
  h.engine.onBufferChange = (state) => buffers.push(state);
  h.players[0].buffering(1);
  h.players[0].buffering(3, 42);
  await new Promise((resolve) => setTimeout(resolve, 230));
  assert.equal(buffers.at(-1).buffering, true);
  assert.equal(buffers.at(-1).bufferingPercent, 42);
  h.players[0].buffering(2);
  assert.equal(h.states.at(-1).bufferingPercent, undefined, 'BUFFERING_END clears the percent');
  const count = buffers.length;
  h.players[0].buffering(3, 80);
  await new Promise((resolve) => setTimeout(resolve, 230));
  assert.equal(buffers.length, count, 'no stall means no percent is published');
  await h.engine.release();
});

test('player clamps a long buffer report to the song duration', async () => {
  const h = await bufferedPlayingHarness();
  h.players[0].time(170000);
  h.players[0].buffering(4, 60000);
  h.players[0].time(175000);
  assert.equal(h.states.at(-1).bufferedAhead, 5000);
  await h.engine.release();
});

test('buffering start and end publish the buffering flag without changing the endpoint', async () => {
  const h = await bufferedPlayingHarness();
  h.players[0].buffering(4, 12000);
  h.players[0].time(3000);
  const ahead = h.states.at(-1).bufferedAhead;
  h.players[0].buffering(1);
  assert.equal(h.states.at(-1).buffering, true);
  assert.equal(h.states.at(-1).loading, true);
  assert.equal(h.states.at(-1).bufferedAhead, ahead);
  h.players[0].buffering(2);
  assert.equal(h.states.at(-1).buffering, false);
  assert.equal(h.states.at(-1).loading, false);
  assert.equal(h.states.at(-1).bufferedAhead, ahead);
  await h.engine.release();
});

test('pause keeps the buffer but never shows buffering for a paused user', async () => {
  const h = await bufferedPlayingHarness();
  h.players[0].buffering(4, 12000);
  h.players[0].time(3000);
  assert.equal(h.states.at(-1).bufferedAhead, 9000);
  await h.engine.pause();
  assert.equal(h.states.at(-1).bufferedAhead, 9000, 'the buffered audio is still there');
  assert.equal(h.states.at(-1).buffering, false);
  const count = h.states.length;
  h.players[0].buffering(1);
  assert.equal(h.states.length, count, 'BUFFERING_START while paused does not publish');
  assert.equal(h.states.at(-1).buffering, false);
  await h.engine.release();
});

test('seek immediately hides the old buffer and waits for seekDone plus fresh data', async () => {
  const h = await bufferedPlayingHarness({ manualSeekDone: true });
  h.engine.seekSettleMs = 0;
  h.players[0].buffering(4, 12000);
  h.players[0].time(3000);
  assert.equal(h.states.at(-1).bufferedAhead, 9000);
  h.engine.seek(60000);
  assert.equal(h.states.at(-1).bufferedAhead, undefined, 'the old layer is invalidated');
  h.players[0].buffering(4, 8000);
  h.players[0].time(61000);
  assert.equal(h.states.at(-1).bufferedAhead, undefined, 'a report before seekDone is ignored');
  h.players[0].seekDone(60000);
  assert.equal(h.states.at(-1).bufferedAhead, undefined, 'seekDone still waits for new data');
  h.players[0].buffering(4, 6000);
  h.players[0].time(62000);
  assert.equal(h.states.at(-1).bufferedAhead, 4000);
  await h.engine.release();
});

test('a missing seekDone is bounded by the seek guard instead of hiding forever', async () => {
  const h = await bufferedPlayingHarness({ manualSeekDone: true });
  h.engine.seekGuardMs = 0;
  h.engine.seekSettleMs = 0;
  h.engine.seek(1000);
  h.players[0].buffering(4, 5000);
  h.players[0].time(2000);
  assert.equal(h.states.at(-1).bufferedAhead, 4000);
  await h.engine.release();
});

test('repeated CACHED_DURATION reports do not publish extra states', async () => {
  const h = await bufferedPlayingHarness();
  const before = h.states.length;
  for (let i = 0; i < 10; i++) { h.players[0].buffering(4, 12000); }
  assert.equal(h.states.length, before, 'buffer reports wait for the timeUpdate cadence');
  h.players[0].time(1000);
  assert.equal(h.states.length, before + 1);
  assert.equal(h.states.at(-1).bufferedAhead, 11000);
  await h.engine.release();
});

test('runtime preserves the endpoint on pause and clears it on a new track or stop', async () => {
  const h = runtimeHarness();
  await h.runtime.play(track('a'), [track('a')]);
  h.engine.buffer(12000);
  assert.equal(h.runtime.snapshot().state.bufferedAhead, 12000);
  await h.runtime.pause();
  assert.equal(h.runtime.snapshot().state.bufferedAhead, 12000, 'pause does not discard playable audio');
  assert.equal(h.runtime.snapshot().state.buffering, false);
  await h.runtime.play(track('b'), [track('b')]);
  assert.equal(h.runtime.snapshot().state.bufferedAhead, undefined, 'a new track never reuses the old endpoint');
  h.engine.buffer(5000);
  await h.runtime.stop();
  assert.equal(h.runtime.snapshot().state.bufferedAhead, undefined);
  assert.equal(h.runtime.snapshot().state.buffering, false);
});

test('a short settle window after seekDone drops pre-seek stragglers', async () => {
  const h = await bufferedPlayingHarness({ manualSeekDone: true });
  h.engine.seekSettleMs = 20;
  h.engine.seek(60000);
  h.players[0].seekDone(60000);
  h.players[0].buffering(4, 5000);
  h.players[0].time(60500);
  assert.equal(h.states.at(-1).bufferedAhead, undefined, 'a straggler right after seekDone is ignored');
  await new Promise((resolve) => setTimeout(resolve, 30));
  h.players[0].buffering(4, 5000);
  h.players[0].time(60500);
  assert.equal(h.states.at(-1).bufferedAhead, 5000, 'fresh reports are accepted after the settle window');
  await h.engine.release();
});

test('buffer updates still reach the UI during a stall without extra playback state transitions', async () => {
  const h = await bufferedPlayingHarness(); const updates = [];
  h.engine.onBufferChange = state => updates.push(state);
  h.players[0].buffering(4, 12000); h.players[0].time(3000); h.players[0].buffering(1);
  const before = h.states.length;
  h.players[0].buffering(4, 1000);
  await new Promise(resolve => setTimeout(resolve, 230));
  assert.equal(h.states.length, before, 'no full playback event while updating an estimate');
  assert.equal(updates.at(-1).bufferedAhead, 1000);
  assert.equal(updates.at(-1).buffering, true);
  await h.engine.release();
});

test('an exhausted old buffer estimate becomes unknown rather than claiming a permanent zero', async () => {
  const h = await bufferedPlayingHarness();
  h.players[0].buffering(4, 12000); h.players[0].time(12000);
  assert.equal(h.states.at(-1).bufferedAhead, undefined);
  h.players[0].time(13000);
  assert.equal(h.states.at(-1).bufferedAhead, undefined);
  h.players[0].buffering(4, 0); h.players[0].time(13000);
  assert.equal(h.states.at(-1).bufferedAhead, 0, 'a real zero remains distinct');
  h.players[0].time(13100);
  assert.equal(h.states.at(-1).bufferedAhead, undefined, 'progress proves that old zero is no longer a current measurement');
  await h.engine.release();
});

test('rapid seeks are serialized/coalesced and an old completion cannot unlock the newest target', async () => {
  const h = await bufferedPlayingHarness({ manualSeekDone: true });
  h.engine.seekSettleMs = 0;
  const player = h.players[0]; player.time(10000);
  h.engine.seek(60000); h.engine.seek(90000); h.engine.seek(120000);
  assert.equal(player.seekValue, 60000, 'only one native seek can be outstanding');
  player.seekDone(60000);
  assert.equal(player.seekValue, 120000, 'intermediate requests coalesce to the last target');
  player.seekDone(60000); player.buffering(4, 5000); player.time(60500);
  assert.equal(h.states.at(-1).bufferedAhead, undefined);
  assert.notEqual(h.states.at(-1).position, 60500, 'old progress cannot publish during the newer seek');
  player.seekDone(120000); player.buffering(4, 5000); player.time(120500);
  assert.equal(h.states.at(-1).bufferedAhead, 4500);
  assert.equal(h.states.at(-1).position, 120500);
  await h.engine.release();
});

test('a seek timeout alone cannot accept a buffer report at the old position', async () => {
  const h = await bufferedPlayingHarness({ manualSeekDone: true });
  h.engine.seekGuardMs = 0; h.engine.seekSettleMs = 0;
  h.engine.seek(60000);
  h.players[0].time(1000); h.players[0].buffering(4, 12000);
  assert.equal(h.states.at(-1).bufferedAhead, undefined);
  h.players[0].time(60000); h.players[0].buffering(4, 12000); h.players[0].time(61000);
  assert.equal(h.states.at(-1).bufferedAhead, 11000);
  await h.engine.release();
});

test('pending buffer display timers are cancelled on track changes and player release', async () => {
  const h = await bufferedPlayingHarness(); const updates = [];
  h.engine.onBufferChange = state => updates.push(state);
  h.players[0].buffering(4, 12000);
  await h.engine.play(track('b'));
  await new Promise(resolve => setTimeout(resolve, 230));
  assert.equal(updates.length, 0);
  await h.players[1].emit('initialized'); h.players[1].buffering(4, 5000);
  await h.engine.release();
  await new Promise(resolve => setTimeout(resolve, 230));
  assert.equal(updates.length, 0);
});

test('the native buffer snapshot uses seconds and fills missing event estimates without extra network requests', async () => {
  let queries = 0;
  const h = await bufferedPlayingHarness({ playbackInfo: async () => { queries++; return { buffer_duration: 12 }; } });
  h.players[0].time(4000);
  await new Promise(resolve => setImmediate(resolve));
  h.players[0].time(5000);
  assert.equal(h.states.at(-1).bufferedAhead, 11000);
  for (let i = 0; i < 10; i++) h.players[0].time(5000 + i);
  assert.equal(queries, 1, 'native snapshots are single-flight and throttled');
  await h.engine.release();
});

test('late native buffer snapshots cannot overwrite a newer seek, song, or CACHED_DURATION event', async () => {
  let resolve;
  const h = await bufferedPlayingHarness({ manualSeekDone: true, playbackInfo: () => new Promise(r => { resolve = r; }) });
  h.players[0].time(1000);
  h.players[0].buffering(4, 5000);
  resolve({ buffer_duration: 120 });
  await new Promise(r => setImmediate(r));
  h.players[0].time(2000);
  assert.equal(h.states.at(-1).bufferedAhead, 4000, 'the newer event wins');
  await h.engine.play(track('b')); await h.players[1].emit('initialized');
  h.players[1].time(1000); h.engine.seek(60000); resolve({ buffer_duration: 120 });
  await new Promise(r => setImmediate(r));
  assert.equal(h.states.at(-1).bufferedAhead, undefined);
  await h.engine.release();
});

test('an unsupported native buffer snapshot zero does not claim the live stream has no buffered audio', async () => {
  const h = await bufferedPlayingHarness({ playbackInfo: async () => ({ buffer_duration: 0 }) });
  h.players[0].time(1000); await new Promise(r => setImmediate(r)); h.players[0].time(2000);
  assert.equal(h.states.at(-1).bufferedAhead, undefined);
  await h.engine.release();
});

// ---------------------------------------------------------------------------
// Local listening statistics (device-only play history).
// ---------------------------------------------------------------------------
test('listening stats aggregate the window, streak and busiest slots', () => {
  const { summarize } = load('utils/ListeningStats');
  const now = new Date(2026, 9, 28, 15, 30).getTime();
  const at = (offset, hour) => new Date(2026, 9, 28 + offset, hour, 0).getTime();
  const plays = [
    { at: at(0, 14), artist: 'A', album: 'X', ms: 180000 },
    { at: at(0, 15), artist: 'A', album: 'X', ms: 120000 },
    { at: at(-1, 9), artist: 'B', album: 'Y', ms: 60000 },
    { at: at(-2, 20), artist: 'C', album: 'Z', ms: 0 },
    { at: at(-10, 20), artist: 'D', album: 'W', ms: 0 },
    { at: at(-30, 20), artist: 'E', album: 'V', ms: 0 },
  ];
  const favorites = [at(0, 10), at(-3, 10), at(-40, 10)];
  const week = summarize({ plays, favorites }, now, 7);
  assert.equal(week.plays, 4);
  assert.equal(week.minutes, 6);
  assert.equal(week.artists, 3);
  assert.equal(week.albums, 3);
  assert.equal(week.favorites, 2);
  assert.equal(week.streak, 3, 'today and the two days before it form the streak');
  assert.deepEqual(week.current, [0, 0, 0, 0, 1, 1, 2]);
  assert.equal(week.busiestHour, 14, '14-16 is the busiest two-hour block');
  assert.equal(week.busiestWeekday, 2, 'Wednesday (0 = Monday)');
  const month = summarize({ plays, favorites }, now, 30);
  assert.equal(month.plays, 5);
  assert.equal(month.artists, 4);
  assert.equal(month.favorites, 2);
  assert.equal(summarize({ plays: [], favorites: [] }, now, 7).empty, true);
  assert.equal(summarize({ plays: [], favorites: [] }, now, 7).streak, 0);
});

test('the library home shows a listening-stats card fed by real playback', () => {
  const home = fs.readFileSync(path.join(root, 'components/LibraryHome.ets'), 'utf8');
  assert.match(home, /ListeningStatsSection\(\)/);
  assert.ok(home.indexOf('ListeningStatsSection()') > home.indexOf("title: '最近添加'"), 'the stats section sits below the album shelves');
  const page = fs.readFileSync(path.join(root, 'pages/Index.ets'), 'utf8');
  assert.match(page, /listeningStats\.recordPlay\(this\.current\)/);
  assert.match(page, /listeningStats\.addListened\(delta\)/);
  assert.match(page, /listeningStats\.recordFavorite\(\)/);
  const card = fs.readFileSync(path.join(root, 'components/ListeningStatsSection.ets'), 'utf8');
  assert.match(card, /summarize\(listeningStats\.snapshot\(\)/);
  assert.match(card, /listeningStatsRevision/);
});

test('shuffle mode tops up its queue with fresh server picks', async () => {
  const h = runtimeHarness();
  let batches = 0;
  h.runtime.setRandomLoader(async () => {
    batches++;
    const tag = 'r' + String(batches);
    return [{ id: tag + 'a', uri: 'https://music.example.com/stream', duration: 1000 },
      { id: tag + 'b', uri: 'https://music.example.com/stream', duration: 1000 }];
  });
  const songs = [track('a'), track('b')];
  await h.runtime.play(songs[0], songs);
  assert.equal(batches, 0, 'a normal list play does not call the server');
  h.runtime.setMode(2);
  await new Promise((resolve) => setTimeout(resolve, 0));
  assert.equal(batches, 1, 'enabling shuffle immediately tops up the queue');
  assert.ok(h.runtime.snapshot().queue.some((entry) => entry.id === 'r1a'));
  await h.runtime.skip(1);
  await h.runtime.skip(1);
  assert.equal(batches, 1, 'the queue is only topped up every third start');
  await h.runtime.skip(1);
  await new Promise((resolve) => setTimeout(resolve, 0));
  assert.equal(batches, 2);
  await h.runtime.shutdown();
});

test('shuffle batches always ask the server and never reuse the cached carousel result', async () => {
  const h = navHarness([undefined,
    subsonicOK({ randomSongs: { song: [{ id: 'first', title: 'First' }] } }),
    subsonicOK({ randomSongs: { song: [{ id: 'second', title: 'Second' }] } })]);
  await h.client.connect('https://music.example.com', 'listener', 'password');
  const first = await h.client.randomSongsBatch(20);
  const second = await h.client.randomSongsBatch(20);
  assert.ok(first[0].id.endsWith('first'));
  assert.ok(second[0].id.endsWith('second'));
  const requests = h.requests.filter((url) => url.pathname.indexOf('getRandomSongs') >= 0);
  assert.equal(requests.length, 2, 'fresh batches bypass the response cache');
  assert.equal(requests[0].searchParams.get('size'), '20');
});

test('the playback mode survives a restart', async () => {
  const h = runtimeHarness();
  await h.runtime.play(track('a'), [track('a'), track('b')]);
  h.runtime.setMode(2);
  await h.runtime.flush();
  assert.equal(h.settings.get('play_mode'), '2');
  const fresh = runtimeHarness({ settings: h.settings });
  assert.equal(fresh.runtime.snapshot().mode, 2, 'a new process restores the saved mode');
  fresh.runtime.setMode(1);
  await fresh.runtime.flush();
  assert.equal(h.settings.get('play_mode'), '1');
  await h.runtime.shutdown();
  await fresh.runtime.shutdown();
});

test('listening stats rank top artists and albums, clear store, and scale comparison chart uniformly', () => {
  const { summarize } = load('utils/ListeningStats');
  const now = new Date(2026, 9, 28, 14, 0, 0).getTime();
  const summary = summarize({
    plays: [
      { at: now - 1000, artist: 'Artist A', album: 'Album X', ms: 180000 },
      { at: now - 2000, artist: 'Artist A', album: 'Album X', ms: 120000 },
      { at: now - 3000, artist: 'Artist B', album: 'Album Y', ms: 240000 },
    ],
    favorites: []
  }, now, 7);
  assert.equal(summary.topArtists.length, 2);
  assert.equal(summary.topArtists[0].name, 'Artist A');
  assert.equal(summary.topArtists[0].count, 2);
  assert.equal(summary.topArtists[0].minutes, 5);
  assert.equal(summary.topAlbums[0].name, 'Album X');

  const card = fs.readFileSync(path.join(root, 'components/ListeningStatsSection.ets'), 'utf8');
  assert.match(card, /linePath\(this\.stats\.previous,\s*this\.chartPeak\(this\.stats\)\)/);
  assert.match(card, /linePath\(this\.stats\.current,\s*this\.chartPeak\(this\.stats\)\)/);
});

test('runtime supports playNext, enqueue, removeFromQueue, clearQueue, playShuffled and sleepAfterTrack', async () => {
  const h = runtimeHarness();
  const a = track('a');
  const b = track('b');
  const c = track('c');
  const d = track('d');
  await h.runtime.play(a, [a, b]);
  h.runtime.playNext(c);
  assert.deepEqual(h.runtime.snapshot().queue.map((t) => t.id), ['a', 'c', 'b']);
  h.runtime.enqueue(d);
  assert.deepEqual(h.runtime.snapshot().queue.map((t) => t.id), ['a', 'c', 'b', 'd']);

  // Remove after current
  h.runtime.removeFromQueue(2);
  assert.deepEqual(h.runtime.snapshot().queue.map((t) => t.id), ['a', 'c', 'd']);
  assert.equal(h.runtime.snapshot().currentIndex, 0);

  // Move to index 1 and remove index 0 (before current)
  await h.runtime.skip(1);
  assert.equal(h.runtime.snapshot().current.id, 'c');
  h.runtime.removeFromQueue(0);
  assert.deepEqual(h.runtime.snapshot().queue.map((t) => t.id), ['c', 'd']);
  assert.equal(h.runtime.snapshot().currentIndex, 0);

  // Sleep after track pauses instead of advancing on natural completion
  h.runtime.setSleepAfterTrack(true);
  assert.equal(h.runtime.snapshot().sleepAfterTrack, true);
  h.engine.complete();
  await new Promise((resolve) => setTimeout(resolve, 10));
  assert.equal(h.runtime.snapshot().current.id, 'c');
  assert.equal(h.runtime.snapshot().state.playing, false);
  assert.equal(h.runtime.snapshot().sleepAfterTrack, false);

  await h.runtime.clearQueue();
  assert.equal(h.runtime.snapshot().queue.length, 0);
  await h.runtime.playShuffled([a, b, c]);
  assert.equal(h.runtime.snapshot().queue.length, 3);
  await h.runtime.shutdown();
});

test('playNext pins the next track in shuffle mode and reports no-ops accurately', async () => {
  const h = runtimeHarness();
  const a = track('a');
  const b = track('b');
  const c = track('c');
  const d = track('d');
  h.runtime.setMode(2);
  await h.runtime.play(a, [a, b, c, d], 0);
  assert.equal(h.runtime.playNext(a), false, 'playNext on the current track is a no-op');
  assert.equal(h.runtime.enqueue(b), false, 'enqueue on a duplicate track is a no-op');
  assert.equal(h.runtime.playNext(c), true);
  assert.equal(h.runtime.snapshot().next.track.id, 'c', 'shuffle mode honours playNext as the next target');
  assert.notEqual(h.runtime.snapshot().previous.track.id, 'c', 'previous target stays distinct when queue has >2 tracks');
  h.runtime.skip(1);
  assert.equal(h.runtime.snapshot().current.id, 'c');
  await h.runtime.shutdown();
});

test('streamUri and trackResolver apply updated maxBitRate dynamically on track start', async () => {
  const h = navHarness([undefined, subsonicOK({ searchResult3: { song: [{ id: 's1', title: 'Song 1' }] } })]);
  await h.client.connect('https://music.example.com', 'user', 'pass');
  const [song] = await h.client.songs('');
  assert.ok(!song.uri.includes('maxBitRate='));
  h.client.setMaxBitRate(128);
  const updatedUri = h.client.streamUri(song);
  assert.ok(updatedUri.includes('maxBitRate=128'));
  const radio = { id: 'radio:1', name: 'FM', artist: 'Live', album: 'Radio', duration: 0, uri: 'https://radio.example.com/stream', cover: '' };
  assert.equal(h.client.streamUri(radio), 'https://radio.example.com/stream');

  const rt = runtimeHarness();
  rt.runtime.setTrackResolver((item) => ({ ...item, uri: h.client.streamUri(item) }));
  await rt.runtime.play(song, [song], 0);
  assert.ok(rt.engine.current.uri.includes('maxBitRate=128'));
  await rt.runtime.shutdown();
});

test('listening stats refresh on calendar day rollover', () => {
  const storage = new Map();
  const { ListeningStatsStore } = load('services/ListeningStatsStore', {
    '@kit.PerformanceAnalysisKit': { hilog: { info() {}, warn() {}, error() {} } },
    '@kit.CoreFileKit': { fileIo: { OpenMode: { CREATE: 1, WRITE_ONLY: 2, TRUNC: 4 }, readTextSync() { throw new Error('missing'); } } }
  }, {
    AppStorage: { setOrCreate(key, value) { storage.set(key, value); } }
  });
  const store = new ListeningStatsStore();
  const day1 = new Date(2026, 9, 28, 23, 59, 0).getTime();
  const sameDay = new Date(2026, 9, 28, 23, 59, 30).getTime();
  const day2 = new Date(2026, 9, 29, 0, 0, 5).getTime();
  store.recordPlay(track('a'), day1);
  const rev1 = storage.get('listeningStatsRevision');
  store.refreshIfDayChanged(sameDay);
  assert.equal(storage.get('listeningStatsRevision'), rev1);
  store.refreshIfDayChanged(day2);
  assert.equal(storage.get('listeningStatsRevision'), rev1 + 1);
});

test('EntryAbility compares against AppStorage dayMode and PersonalBrowser/LibraryHome edge cases are guarded', () => {
  const ability = fs.readFileSync(path.join(root, 'entryability/EntryAbility.ets'), 'utf8');
  assert.match(ability, /AppStorage\.get<boolean>\(DAY_MODE_STORAGE_KEY\)/);
  assert.match(ability, /listeningStats\.refreshIfDayChanged\(\)/);

  const browser = fs.readFileSync(path.join(root, 'components/PersonalBrowser.ets'), 'utf8');
  assert.match(browser, /headerCount = \(this\.loading \|\| this\.error \|\| this\.empty\(\)\) \? 2 : 1/);
  assert.match(browser, /capturedEpoch !== this\.epoch \|\| index < 0 \|\| index >= this\.tracks\.length \|\| this\.tracks\[index\]\.id !== track\.id/);

  const home = fs.readFileSync(path.join(root, 'components/LibraryHome.ets'), 'utf8');
  assert.match(home, /\(item\.album \? '打开专辑 ' : '播放歌曲 '\) \+ item\.title/);
});

test('client maps audio quality bitrate, searchAll, playlist removal, and album/artist starring', async () => {
  const h = navHarness([
    undefined,
    subsonicOK({
      searchResult3: {
        song: [{ id: 's1', title: 'Song 1', artistId: 'ar1', suffix: 'flac', bitRate: 900, samplingRate: 44100, bitDepth: 16, size: 2048000 }],
        album: [{ id: 'al1', name: 'Album 1', artist: 'Artist 1' }],
        artist: [{ id: 'ar1', name: 'Artist 1', albumCount: 2 }]
      }
    }),
    subsonicOK({}),
    subsonicOK({}),
    subsonicOK({})
  ]);
  await h.client.connect('https://music.example.com', 'user', 'pass');
  h.client.setMaxBitRate(192);
  const found = await h.client.searchAll('test');
  assert.equal(found.songs[0].suffix, 'flac');
  assert.equal(found.songs[0].bitRate, 900);
  assert.equal(found.songs[0].artistId, 'ar1');
  assert.ok(found.songs[0].uri.includes('maxBitRate=192'));
  assert.equal(found.albums.length, 1);
  assert.equal(found.artists.length, 1);

  await h.client.removePlaylistSongs('pl1', [1, 3]);
  const removeUrl = h.requests.at(-1);
  assert.equal(removeUrl.searchParams.getAll('songIndexToRemove').join(','), '3,1');

  await h.client.setAlbumStar(found.albums[0], true);
  assert.equal(h.requests.at(-1).searchParams.get('albumId'), 'al1');
  await h.client.setArtistStar(found.artists[0], true);
  assert.equal(h.requests.at(-1).searchParams.get('artistId'), 'ar1');
});

test('server favorites supports optimistic album and artist starring with rollback', async () => {
  const { ServerFavorites } = load('services/ServerFavorites');
  let failArtist = false;
  const sync = new ServerFavorites();
  sync.bind({
    async starred() {
      return {
        songs: [],
        albums: [{ id: 'al1', remoteId: 'al1', title: 'A1', artist: 'R1', cover: '', duration: 0, songCount: 1, year: 2020 }],
        artists: [],
        warning: ''
      };
    },
    async setSongStar() {},
    async setAlbumStar() {},
    async setArtistStar() { if (failArtist) throw new Error('network'); }
  });
  await sync.refresh();
  assert.deepEqual(sync.snapshot().albumIds, ['al1']);
  await sync.toggleAlbum({ id: 'al1', remoteId: 'al1', title: 'A1', artist: 'R1', cover: '', duration: 0, songCount: 1, year: 2020 });
  assert.deepEqual(sync.snapshot().albumIds, []);

  failArtist = true;
  await assert.rejects(sync.toggleArtist({ id: 'ar1', remoteId: 'ar1', name: 'R1', cover: '', albumCount: 1 }));
  assert.deepEqual(sync.snapshot().artistIds, []);
});

test('parseStructuredTracks merges bilingual translation lines within timestamp tolerance', () => {
  const lyricsUtils = load('utils/LyricsUtils');
  const doc = lyricsUtils.parseStructuredTracks([
    { synced: true, line: [{ start: 1000, value: 'Hello' }, { start: 3000, value: 'World' }] },
    { synced: true, line: [{ start: 1100, value: '你好' }, { start: 3050, value: '世界' }] }
  ], 'Navidrome');
  assert.equal(doc.lines[0].text, 'Hello');
  assert.equal(doc.lines[0].translation, '你好');
  assert.equal(doc.lines[1].translation, '世界');
});

test('theme mode supports system, day and night resolution and legacy migration', () => {
  const storage = new Map();
  const modes = [];
  const appTheme = load('services/AppTheme', {
    '@kit.AbilityKit': { ConfigurationConstant: { ColorMode: { COLOR_MODE_NOT_SET: -1, COLOR_MODE_DARK: 0, COLOR_MODE_LIGHT: 1 } } },
    '@kit.ArkUI': { window: { async getLastWindow() { return { async setWindowSystemBarProperties() {} }; } } },
  }, {
    AppStorage: { setOrCreate(key, value) { storage.set(key, value); } },
  });
  const context = { getApplicationContext() { return { setColorMode(mode) { modes.push(mode); } }; } };
  assert.equal(appTheme.parseThemeMode('', 'false'), 'night');
  assert.equal(appTheme.parseThemeMode('', 'true'), 'day');
  assert.equal(appTheme.parseThemeMode('system', 'false'), 'system');
  appTheme.setThemeMode(context, 'system', 0);
  assert.equal(storage.get('dayMode'), false);
  assert.equal(storage.get('palette').background, '#000000');
  assert.equal(modes.at(-1), -1);
  appTheme.setThemeMode(context, 'system', 1);
  assert.equal(storage.get('dayMode'), true);
  assert.equal(storage.get('palette').background, '#FFFFFF');
});

test('PersonalBrowser refreshes playlist-songs route on content revision change', () => {
  const browser = fs.readFileSync(path.join(root, 'components/PersonalBrowser.ets'), 'utf8');
  assert.match(browser, /this\.route\.kind === 'playlist-songs'/);
  assert.match(browser, /AlphabetIndexer\(/);
  assert.match(browser, /source\.removeSongs\(playlist, \[index\]\)/);
});

test('track menu reuses compact bindSheet chrome instead of system action menu', () => {
  const page = fs.readFileSync(path.join(root, 'pages/Index.ets'), 'utf8');
  const openMenu = page.slice(page.indexOf('  private openTrackMenu('), page.indexOf('  @Builder\r\n  private playerHeader()') >= 0
    ? page.indexOf('  @Builder\r\n  private playerHeader()') : page.indexOf('  private playerHeader()'));
  assert.doesNotMatch(openMenu, /showActionMenu/);
  assert.match(openMenu, /this\.presentPlayerSheet\(true\)/);
  assert.match(openMenu, /this\.playerPanel = 'track-menu'/);

  const menuSheet = page.slice(page.indexOf('  private trackMenuSheet()'), page.indexOf('  private actionsSheet()'));
  assert.match(menuSheet, /width\(36\)\.height\(4\)\.borderRadius\(2\)/);
  assert.match(menuSheet, /this\.favorites\.includes\(this\.menuTrack\.id\)/);
  assert.match(menuSheet, /this\.player\.playNext\(/);
  assert.match(menuSheet, /this\.player\.enqueue\(/);
  assert.match(menuSheet, /this\.playlistPanel\(\)/);
  assert.match(menuSheet, /this\.trackInfoPanel\(\)/);
  assert.match(menuSheet, /this\.openAlbumForTrack\(/);
  assert.match(menuSheet, /this\.openArtistForTrack\(/);
  assert.match(menuSheet, /this\.menuRemoveAction/);

  const playerSheet = page.slice(page.indexOf('  private playerSheet()'), page.indexOf('  private queueRemoveSwipe('));
  assert.match(playerSheet, /this\.playerPanel === 'track-menu'\) \{\s*this\.trackMenuSheet\(\)/);
});
