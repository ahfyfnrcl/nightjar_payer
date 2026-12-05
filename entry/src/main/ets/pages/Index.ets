import { common, Want } from '@kit.AbilityKit';
import { HdsTabs, HdsTabsController, DividerMode, hdsMaterial } from '@kit.UIDesignKit';
import { Track, ServerConfig, SubsonicSong } from '../model/Track';
import { LibraryStore } from '../services/LibraryStore';
import { CredentialStore } from '../services/CredentialStore';
import { NavidromeClient, SubsonicFailure } from '../services/NavidromeClient';
import { Album, AuthSession } from '../model/Library';
import { filterLibraryTracks } from '../utils/LibraryUtils';
import { LibraryHome } from '../components/LibraryHome';
import { MyLibrary } from '../components/MyLibrary';
import { PersonalLibrarySource, PersonalLibraryStale } from '../services/PersonalLibrarySource';
import { PersonalSnapshot, MusicPlaylist, MusicArtist, GlobalSearchResult, PersonalRoute } from '../model/PersonalLibrary';
import { LyricsView } from '../components/LyricsView';
import { LyricsService } from '../services/LyricsService';
import { LyricsDocument, LyricsOptions, defaultLyricsOptions, readLyricsOptions } from '../model/Lyrics';
import { ServerFavorites, FavoritesSnapshot } from '../services/ServerFavorites';
import { CoverArt } from '../components/CoverArt';
import { PlayerPager } from '../components/PlayerPager';
import { PlayerSongPage } from '../components/PlayerSongPage';
import { PlayerBackdrop } from '../components/PlayerBackdrop';
import { CoverColorService } from '../services/CoverColorService';
import { BackdropShades } from '../model/PlayerBackdrop';
import { RgbColor, appPalette, coverIdentity, neutralShades, playbackPalette, shadesFor } from '../utils/CoverColorUtils';
import { QueueTarget } from '../utils/PlaybackPaging';
import { PlaybackRuntime, playbackRuntime, PlaybackSnapshot } from '../services/PlaybackRuntime';
import { formatTime, normalizeServerUrl, serverUrlCandidates } from '../utils/MusicUtils';
import { pageToTabIndex, tabIndexToPage, PlaybackTabIntent } from '../utils/NavigationUtils';
import { ThemePalette, darkTheme, paletteFor } from '../theme/MusicTheme';
import {
  ThemeMode, setDayMode, setThemeMode, resolveDayMode, applySystemBars,
  DAY_MODE_PREFERENCE_KEY, THEME_MODE_PREFERENCE_KEY, COVER_TINT_PREFERENCE_KEY
} from '../services/AppTheme';
import { listeningStats } from '../services/ListeningStatsStore';

// 应用内含服务器地址配置（且电台为外部流），审核要求应用内提供公开可用的举报途径。
// 换成实际受理邮箱即可，其他逻辑不用改。
const REPORT_EMAIL = 'ahfyfnrcl@gmail.com';

// 冷启动随机选歌后是否自动出声，存在设备本地偏好里；选歌本身始终执行。
const STARTUP_AUTOPLAY_KEY = 'startup_autoplay';
const MAX_BITRATE_KEY = 'max_bitrate';
const SEARCH_HISTORY_KEY = 'search_history';
const APP_VERSION = '2.0.0';

// Only the play control is custom. HdsTabs owns the capsule, other items and selection.
@Component
struct PlaybackTabButton {
  @StorageProp('palette') @Watch('onPaletteChanged') palette: ThemePalette = darkTheme;
  @Prop selected: boolean = false;
  @Prop playing: boolean = false;
  @Prop loading: boolean = false;
  @Prop hasTrack: boolean = false;
  @Prop progress: number = 0;
  onPress: () => void = () => {};
  onTouchStart: () => void = () => {};
  onTouchCancel: () => void = () => {};
  @State private baseColors: Array<[string, number]> = [];
  @State private fadeColors: Array<[string, number]> = [];
  @State private fadeOpacity: number = 0;
  private fadeReady: boolean = false;
  private fadeBusy: boolean = false;
  private pendingColors: Array<[string, number]> | undefined = undefined;

  aboutToAppear(): void {
    const colors = this.colorsFor(this.palette);
    this.baseColors = colors;
    this.fadeColors = colors;
    this.fadeReady = true;
  }

  private colorsFor(palette: ThemePalette): Array<[string, number]> {
    return [[palette.gradientStart, 0], [palette.gradientMiddle, 0.55], [palette.gradientEnd, 1]];
  }

  // 封面换色会整体替换调色板；两层渐变交叉淡入，避免按钮突然跳色。
  private onPaletteChanged(): void {
    if (!this.fadeReady) { return; }
    const next = this.colorsFor(this.palette);
    // 连续切歌时只保留最后一次目标，避免淡入中途被重置回上一个颜色。
    if (this.fadeBusy) { this.pendingColors = next; return; }
    this.startFade(next);
  }

  private startFade(next: Array<[string, number]>): void {
    this.fadeBusy = true;
    this.baseColors = this.fadeColors;
    this.fadeColors = next;
    this.fadeOpacity = 0;
    this.getUIContext().animateTo({
      duration: 520, curve: Curve.EaseInOut,
      onFinish: () => {
        this.baseColors = next;
        this.fadeOpacity = 0;
        this.fadeBusy = false;
        const pending = this.pendingColors;
        this.pendingColors = undefined;
        if (pending) { this.startFade(pending); }
      }
    }, () => { this.fadeOpacity = 1; });
  }

  build() {
    Button({ type: ButtonType.Circle }) {
      Stack() {
        Column().width(44).height(44).borderRadius(22)
          .linearGradient({ angle: 130, colors: this.baseColors })
        Column().width(44).height(44).borderRadius(22)
          .linearGradient({ angle: 130, colors: this.fadeColors }).opacity(this.fadeOpacity)
        if (this.hasTrack) {
          Progress({ value: Math.max(0, Math.min(100, this.progress)), total: 100, type: ProgressType.Ring })
            .width(44).height(44)
            .color(this.palette.onPrimary)
            .backgroundColor(Color.Transparent)
            .style({ strokeWidth: 2 })
        }
        if (this.loading) {
          LoadingProgress().width(20).height(20).color(this.palette.onPrimary)
        } else {
          Image(this.playing ? $r('app.media.ic_pause') : $r('app.media.ic_play'))
            .width(24).height(24).fillColor(this.palette.onPrimary)
        }
      }.width(44).height(44)
    }.id('nav-listening').width(44).height(44).aspectRatio(1).borderRadius(22).clip(true).stateEffect(false)
      .backgroundColor(Color.Transparent)
      .accessibilityText(!this.selected ? '听歌，打开播放页' : this.playing ? '听歌，暂停' : '听歌，播放')
      .accessibilitySelected(this.selected)
      .onTouch((event: TouchEvent) => {
        if (event.type === TouchType.Down) {
          this.onTouchStart();
        } else if (event.type === TouchType.Cancel) {
          this.onTouchCancel();
        }
      })
      .onClick(() => this.onPress())
  }
}

@Entry
@Component
struct Index {
  @StorageProp('playerTopInsetPx') topInsetPx: number = 0;
  @StorageProp('playerBottomInsetPx') bottomInsetPx: number = 0;
  @StorageProp('playerNavigationMaterial') navigationMaterial: hdsMaterial.MaterialType = hdsMaterial.MaterialType.ADAPTIVE;
  @StorageProp('palette') @Watch('onPaletteChanged') palette: ThemePalette = darkTheme;
  @StorageProp('dayMode') @Watch('onDayModeChanged') dayMode: boolean = true;
  @StorageProp('themeMode') themeMode: ThemeMode = 'day';
  @State private backdropShades: BackdropShades = neutralShades(darkTheme.background);
  @State private playbackPalette: ThemePalette = darkTheme;
  @State tab: number = 0;
  @State remoteTracks: Track[] = [];
  @State favorites: string[] = [];
  @State starredAlbumIds: string[] = [];
  @State starredArtistIds: string[] = [];
  @State favoritePending: string[] = [];
  @State startupAutoplay: boolean = true;
  @State coverTintEnabled: boolean = true;
  @State maxBitRate: number = 0;
  @State customTimerInput: string = '';
  @State privacyVisible: boolean = false;
  @State globalSearchQuery: string = '';
  @State globalSearchLoading: boolean = false;
  @State globalSearchError: string = '';
  @State globalSearchResult: GlobalSearchResult = { songs: [], albums: [], artists: [] };
  @State searchHistory: string[] = [];
  @State lyricsOptions: LyricsOptions = defaultLyricsOptions();
  @State lyricsDocument: LyricsDocument | undefined = undefined;
  @State lyricsLoading: boolean = false;
  @State lyricsMessage: string = '';
  @State personalRevision: number = 0;
  @State current: Track | undefined = undefined;
  @State playing: boolean = false;
  @State loading: boolean = false;
  @State playbackFailed: boolean = false;
  @State playbackPosition: number = 0;
  // 拖动期间 timeUpdate 仍在推送真实位置，若直接绑定会把手柄拽回去；
  // 拖动时改用这里保存的手指位置，松手后清空。
  @State private scrubPosition: number | undefined = undefined;
  @State duration: number = 0;
  @State bufferedAhead: number | undefined = undefined;
  @State queue: Track[] = [];
  @State @Watch('onSheetVisibilityChanged') queueVisible: boolean = false;
  @State showModePanel: boolean = false;
  @State playerPanel: string = 'mode';
  @State sleepTimerMinutes: number = 0;
  @State sleepTimerEndsAt: number = 0;
  @State sleepAfterTrack: boolean = false;
  @State private sleepNow: number = 0;
  @State pickerPlaylists: MusicPlaylist[] = [];
  @State pickerLoading: boolean = false;
  @State pickerError: string = '';
  @State pickerQuery: string = '';
  @State pickerSaving: boolean = false;
  private pickerTargetTrack: Track | undefined = undefined;
  @State private menuTrack: Track | undefined = undefined;
  @State private hasMenuRemoveAction: boolean = false;
  @State private trackMenuSubPanel: string = 'menu';
  private menuRemoveAction: (() => void) | undefined = undefined;
  @State playerViewportHeight: number = 640;
  @State playerViewportWidth: number = 390;
  @State currentIndex: number = -1;
  @State playerWindow: QueueTarget[] = [];
  @State mode: number = 0;
  @State search: string = '';
  @State serverUrl: string = '';
  @State username: string = '';
  @State password: string = '';
  @State connected: boolean = false;
  @State editingAccount: boolean = true;
  @State loginStatus: string = '';
  @State loginError: string = '';
  @State activeServerUrl: string = '';
  @State activeUsername: string = '';
  @State serverDescription: string = '';
  @State libraryRevision: number = 0;
  @State accountRevision: number = 0;
  @State connecting: boolean = false;
  @State fetching: boolean = false;
  @State remoteQuery: string = '';
  @State remoteOffset: number = 0;
  @State hasMore: boolean = false;
  @State status: string = '';
  private library: LibraryStore | undefined = undefined;
  private credentials: CredentialStore = new CredentialStore();
  private client: NavidromeClient = new NavidromeClient();
  private player: PlaybackRuntime = playbackRuntime;
  private unsubscribePlayback: () => void = () => {};
  private playbackSequence: number = -1;
  private playbackQueueVersion: number = -1;
  private playbackMode: number = -1;
  private playbackErrorVersion: number = -1;
  private queryGeneration: number = 0;
  private authGeneration: number = 0;
  private libraryBack: () => boolean = () => false;
  private myBack: () => boolean = () => false;
  private tabsController: HdsTabsController = new HdsTabsController();
  // bindSheet dismiss animation and a following open can race: opening while the
  // previous sheet is still closing makes it flash closed. Serialize opens with a
  // short delay measured from the last close.
  private sheetClosedAt: number = 0;
  private pendingSheetOpen: number = -1;
  private pickerEpoch: number = 0;
  private pickerMutationEpoch: number = 0;
  private favoriteSync: ServerFavorites = new ServerFavorites();
  private unsubscribeFavorites: () => void = () => {};
  private lyricsService: LyricsService = new LyricsService();
  private coverColors: CoverColorService = new CoverColorService();
  private backdropIdentity: string = '';
  private backdropSeed: RgbColor | undefined = undefined;
  private backdropReady: boolean = false;
  private basePalette: ThemePalette = darkTheme;
  private publishedTintSignature: string = '';
  private lyricsEpoch: number = 0;
  private lyricsTrack: string = '';
  private settingsWrites: Promise<void> = Promise.resolve();

  private myNavigation: NavPathStack = new NavPathStack();
  private settingsScroller: Scroller = new Scroller();
  private personalSource: PersonalLibrarySource = new PersonalLibrarySource((): PersonalSnapshot => ({
    accountKey: this.activeServerUrl + '|' + this.activeUsername + ':' + this.accountRevision,
    connected: this.connected, username: this.activeUsername
  }), () => this.client);
  private libraryNavigation: NavPathStack = new NavPathStack();
  private songsScroller: Scroller = new Scroller();
  private searchScroller: Scroller = new Scroller();
  private queueScroller: Scroller = new Scroller();
  private songsSearchTimer: number = -1;
  private globalSearchTimer: number = -1;
  private sleepTickTimer: number = -1;
  private globalSearchEpoch: number = 0;
  private pendingQueueScroll: number = -1;
  private playbackTabIntent: PlaybackTabIntent = new PlaybackTabIntent();
  private statsSequence: number = -1;
  private statsPosition: number = 0;
  private statsObservedAt: number = 0;

  private openSongs(): void {
    const pages = this.libraryNavigation.getAllPathName();
    if (pages[pages.length - 1] !== 'all-songs') {
      this.libraryNavigation.pushPathByName('all-songs', null);
    }
  }

  private openSearch(initialQuery: string = ''): void {
    this.tab = 1;
    const pages = this.libraryNavigation.getAllPathName();
    if (pages[pages.length - 1] !== 'global-search') {
      this.libraryNavigation.pushPathByName('global-search', null);
    }
    if (initialQuery.trim()) {
      this.globalSearchQuery = initialQuery.trim();
      this.runGlobalSearch(true);
    }
  }

  private pushAlbumDetail(album: Album): void {
    this.tab = 1;
    const pages = this.libraryNavigation.getAllPathName();
    const topIndex = pages.length - 1;
    if (topIndex >= 0 && pages[topIndex] === 'album-detail') {
      const topParam = this.libraryNavigation.getParamByIndex(topIndex) as Album | undefined;
      if (topParam && topParam.id === album.id) { return; }
    }
    this.libraryNavigation.pushPathByName('album-detail', album);
  }

  private pushArtistDetail(artist: MusicArtist): void {
    this.tab = 2;
    const pages = this.myNavigation.getAllPathName();
    const topIndex = pages.length - 1;
    if (topIndex >= 0 && pages[topIndex] === 'my-browser') {
      const topParam = this.myNavigation.getParamByIndex(topIndex) as PersonalRoute | undefined;
      if (topParam && topParam.kind === 'artist-albums' && topParam.artist?.id === artist.id) { return; }
    }
    const route: PersonalRoute = { kind: 'artist-albums', title: artist.name, artist };
    this.myNavigation.pushPathByName('my-browser', route);
  }

  private openAlbumForTrack(track: Track | undefined): void {
    if (!track || !track.albumId || !this.connected) {
      if (track?.album && track.album !== '未知专辑') { this.openSearch(track.album); }
      return;
    }
    const album: Album = {
      id: this.client.accountPrefix('album') + track.albumId, remoteId: track.albumId, title: track.album || '专辑',
      artist: track.artist || '未知歌手', cover: track.cover, duration: track.duration, songCount: 0, year: track.year || 0
    };
    this.pushAlbumDetail(album);
  }

  private openArtistForTrack(track: Track | undefined): void {
    if (!track || !track.artist || track.artist === '未知歌手') { return; }
    if (track.artistId && this.connected) {
      const artist: MusicArtist = {
        id: this.client.accountPrefix('artist') + track.artistId,
        remoteId: track.artistId, name: track.artist, cover: '', albumCount: 0
      };
      this.pushArtistDetail(artist);
      return;
    }
    this.openSearch(track.artist);
  }

  private resolveTrackStream(track: Track): Track {
    if (!this.connected || !track.remoteId) { return track; }
    const uri = this.client.streamUri(track);
    if (uri === track.uri) { return track; }
    return {
      id: track.id,
      title: track.title,
      artist: track.artist,
      album: track.album,
      duration: track.duration,
      uri: uri,
      cover: track.cover,
      coverArtId: track.coverArtId,
      remoteId: track.remoteId,
      albumId: track.albumId,
      artistId: track.artistId,
      year: track.year,
      genre: track.genre,
      suffix: track.suffix,
      bitRate: track.bitRate,
      size: track.size,
      samplingRate: track.samplingRate,
      bitDepth: track.bitDepth
    };
  }

  private openSettings(): void {
    this.tab = 2;
    const names = this.myNavigation.getAllPathName();
    if (names[names.length - 1] !== 'my-settings') { this.myNavigation.pushPathByName('my-settings', null); }
  }

  aboutToAppear(): void {
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      this.library = new LibraryStore(context);
      // Server favorites replace the legacy device-only list; never merge across accounts.
      const config = JSON.parse(this.library.read('server', '{"url":"","username":""}')) as ServerConfig;
      this.serverUrl = config.url;
      this.username = config.username;
      this.lyricsOptions = readLyricsOptions(this.library.read('lyrics_sources_v1', '{}'));
      this.startupAutoplay = this.library.read(STARTUP_AUTOPLAY_KEY, 'true') !== 'false';
      this.coverTintEnabled = this.library.read(COVER_TINT_PREFERENCE_KEY, 'true') !== 'false';
      const savedBitRate = Number(this.library.read(MAX_BITRATE_KEY, '0'));
      this.maxBitRate = [0, 128, 192, 320].includes(savedBitRate) ? savedBitRate : 0;
      try {
        const parsedHistory = JSON.parse(this.library.read(SEARCH_HISTORY_KEY, '[]')) as string[];
        if (Array.isArray(parsedHistory)) {
          this.searchHistory = parsedHistory.filter((item: string): boolean => typeof item === 'string' && !!item.trim()).slice(0, 10);
        }
      } catch (_) { this.searchHistory = []; }
      listeningStats.configure(context);
    } catch (_) {
      this.status = '应用设置读取失败，请重新连接 Navidrome';
    }
    this.restoreSession();
    this.backdropReady = true;
    this.basePalette = paletteFor(this.dayMode);
    this.deriveBackdrop();
    this.unsubscribeFavorites();
    this.unsubscribeFavorites = this.favoriteSync.subscribe((state: FavoritesSnapshot) => {
      this.favorites = state.ids;
      this.starredAlbumIds = state.albumIds;
      this.starredArtistIds = state.artistIds;
      this.favoritePending = state.pending;
    });
    this.unsubscribePlayback();
    // 随机模式补队列的取数入口；播放运行时本身不持有网络客户端。
    this.player.setRandomLoader(() => this.loadShuffleBatch());
    this.player.setTrackResolver((track: Track): Track => this.resolveTrackStream(track));
    this.unsubscribePlayback = this.player.subscribe((snapshot: PlaybackSnapshot) => {
      const state = snapshot.state;
      const changed = snapshot.sequence !== this.playbackSequence ||
        snapshot.queueVersion !== this.playbackQueueVersion || snapshot.mode !== this.playbackMode;
      this.playbackSequence = snapshot.sequence;
      if (snapshot.queueVersion !== this.playbackQueueVersion) {
        this.playbackQueueVersion = snapshot.queueVersion;
        this.queue = snapshot.queue;
      }
      this.playbackMode = snapshot.mode;
      this.current = snapshot.current;
      this.syncBackdrop();
      this.currentIndex = snapshot.currentIndex;
      this.mode = snapshot.mode;
      if (changed) {
        this.syncPlayerWindow(snapshot);
        if (this.connected) { this.loadLyrics(); }
      }
      this.sleepTimerMinutes = snapshot.sleepTimerMinutes;
      this.sleepTimerEndsAt = snapshot.sleepTimerEndsAt;
      this.sleepAfterTrack = snapshot.sleepAfterTrack;
      this.syncSleepTicker();
      this.playing = state.playing;
      this.loading = state.loading;
      this.playbackPosition = state.position;
      this.duration = state.duration;
      this.bufferedAhead = state.bufferedAhead;
      this.playbackFailed = !!snapshot.error;
      if (snapshot.errorVersion !== this.playbackErrorVersion) {
        this.playbackErrorVersion = snapshot.errorVersion;
        if (snapshot.error && this.player.isForeground()) { this.notify(snapshot.error); }
      }
      this.trackListening(snapshot.sequence, state.playing, state.loading, state.position,
        !!this.current && !this.current.id.startsWith('radio:'));
      if (state.playing && this.current && this.player.claimPlaybackStart(snapshot.sequence)) {
        if (!this.current.id.startsWith('radio:')) { listeningStats.recordPlay(this.current); }
        if (this.connected && this.current.remoteId) { this.client.scrobble(this.current, false).catch(() => {}); }
      }
      if (state.playing && this.current && this.connected && !!this.current.remoteId &&
        state.duration > 0 && state.position >= Math.min(state.duration / 2, 240000) && this.player.claimScrobble(snapshot.sequence)) {
        this.client.scrobble(this.current, true).catch(() => {});
      }
    });
  }

  aboutToDisappear(): void {
    ++this.authGeneration;
    ++this.queryGeneration;
    ++this.globalSearchEpoch;
    if (this.songsSearchTimer >= 0) { clearTimeout(this.songsSearchTimer); this.songsSearchTimer = -1; }
    if (this.globalSearchTimer >= 0) { clearTimeout(this.globalSearchTimer); this.globalSearchTimer = -1; }
    if (this.sleepTickTimer >= 0) { clearInterval(this.sleepTickTimer); this.sleepTickTimer = -1; }
    this.resetPlaylistPicker();
    ++this.lyricsEpoch; this.lyricsService.cancel();
    this.coverColors.cancel();
    if (this.pendingSheetOpen >= 0) { clearTimeout(this.pendingSheetOpen); this.pendingSheetOpen = -1; }
    this.unsubscribeFavorites();
    this.favoriteSync.bind(undefined);
    this.unsubscribePlayback();
    // Page removal is not an audio stop. The Ability owns the runtime and queue.
  }

  onPageShow(): void {
    listeningStats.refreshIfDayChanged();
    if (this.connected) { this.favoriteSync.refresh().catch(() => {}); }
  }

  onBackPress(): boolean {
    if (this.queueVisible) { this.queueVisible = false; return true; }
    if (this.tab === 1 && this.libraryBack()) { return true; }
    if (this.tab === 2 && this.myBack()) { return true; }
    if (this.tab !== 0) { this.tab = 0; return true; }
    if (this.playing || this.loading) {
      this.player.moveToBackground().catch(() => this.notify('暂时无法切到后台，请稍后重试'));
      return true;
    }
    return false;
  }

  private notify(message: string): void {
    this.status = message;
    this.getUIContext().getPromptAction().showToast({ message, duration: 3000 });
  }

  // 没有邮件应用时退化成提示邮箱，保证举报途径始终可达。
  private sendReportMail(): void {
    const subject = encodeURIComponent('举报与投诉');
    const body = encodeURIComponent('举报内容：\n所在页面：\n发生时间：\n');
    const want: Want = { action: 'ohos.want.action.sendToData', uri: `mailto:${REPORT_EMAIL}?subject=${subject}&body=${body}` };
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      context.startAbility(want).catch(() => this.notify('未找到可用的邮件应用，请直接发送到 ' + REPORT_EMAIL));
    } catch (_) {
      this.notify('未找到可用的邮件应用，请直接发送到 ' + REPORT_EMAIL);
    }
  }

  private visibleTracks(): Track[] {
    return filterLibraryTracks(this.remoteTracks, this.search);
  }

  private start(track: Track, tracks: Track[], index: number = -1): void {
    this.player.play(track, tracks, index);
  }

  private toggle(): void {
    if (!this.current) {
      const tracks = this.visibleTracks();
      if (tracks.length) {
        this.start(tracks[0], tracks, 0);
      } else {
        this.notify('请先在设置中连接 Navidrome');
      }
    } else if (this.playbackFailed) {
      this.start(this.current, this.queue, this.currentIndex);
    } else if (!this.loading) {
      this.player.toggle();
    }
  }

  // 统计的是本机真实听歌时长：同一曲目内位置增量累加，切歌或暂停后重新对齐。
  private trackListening(sequence: number, playing: boolean, loading: boolean, position: number, countable: boolean): void {
    const now = Date.now();
    if (sequence !== this.statsSequence) {
      this.statsSequence = sequence;
      this.statsPosition = position;
      this.statsObservedAt = now;
      return;
    }
    if (playing && !loading && countable) {
      const delta = position - this.statsPosition;
      // 跳转和重复上报都会偏离真实经过时间，只接受接近它的增量。
      if (delta > 0 && delta <= now - this.statsObservedAt + 2500) { listeningStats.addListened(delta); }
    }
    this.statsPosition = position;
    this.statsObservedAt = now;
  }

  private async loadShuffleBatch(): Promise<Track[]> {
    if (!this.connected) { return []; }
    try { return await this.client.randomSongsBatch(20); }
    catch (_) { return []; }
  }

  private async toggleFavoriteFor(track: Track | undefined): Promise<void> {
    if (!track) { this.notify('播放一首歌后，即可收藏'); return; }
    if (track.id.startsWith('radio:')) { this.notify('电台请从“我的 > 电台”收听'); return; }
    if (!this.connected) { this.notify('请先连接 Navidrome'); return; }
    const account = this.personalSource.snapshot().accountKey;
    const wasFavorite = this.favoriteSync.snapshot().ids.includes(track.id);
    try {
      if (await this.favoriteSync.toggle(track)) {
        this.personalRevision++;
        if (!wasFavorite) { listeningStats.recordFavorite(); }
      }
    } catch (error) {
      if (this.pickerAccountMatches(account)) { this.notify(this.errorText(error as Error)); }
    }
  }

  private async toggleFavoriteAlbum(album: Album): Promise<void> {
    if (!this.connected) { this.notify('请先连接 Navidrome'); return; }
    const account = this.personalSource.snapshot().accountKey;
    try {
      if (await this.favoriteSync.toggleAlbum(album)) { this.personalRevision++; }
    } catch (error) {
      if (this.pickerAccountMatches(account)) { this.notify(this.errorText(error as Error)); }
    }
  }

  private async toggleFavoriteArtist(artist: MusicArtist): Promise<void> {
    if (!this.connected) { this.notify('请先连接 Navidrome'); return; }
    const account = this.personalSource.snapshot().accountKey;
    try {
      if (await this.favoriteSync.toggleArtist(artist)) { this.personalRevision++; }
    } catch (error) {
      if (this.pickerAccountMatches(account)) { this.notify(this.errorText(error as Error)); }
    }
  }

  private errorText(error: Error): string {
    return error instanceof SubsonicFailure ? error.message : '操作失败，请检查网络和设备状态后重试';
  }

  // Switching publishes the palette so every observer re-renders, persists the
  // choice, and keeps the app color mode and system bar glyphs in sync.
  private setThemePreference(mode: ThemeMode): void {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const nextDay = resolveDayMode(mode, context?.config?.colorMode);
    setThemeMode(context, mode, context?.config?.colorMode);
    if (this.library) {
      this.library.write(THEME_MODE_PREFERENCE_KEY, mode)
        .then(() => this.library?.write(DAY_MODE_PREFERENCE_KEY, nextDay ? 'true' : 'false'))
        .catch(() => this.notify('主题已切换，但未能保存到设备'));
    }
    applySystemBars(context, nextDay).catch(() => {});
  }

  private setCoverTint(enabled: boolean): void {
    this.coverTintEnabled = enabled;
    this.deriveBackdrop();
    if (this.library) {
      this.library.write(COVER_TINT_PREFERENCE_KEY, enabled ? 'true' : 'false')
        .catch(() => this.notify('设置已更新，但未能保存到设备'));
    }
  }

  private setMaxBitRatePreference(kbps: number): void {
    this.maxBitRate = kbps;
    this.client.setMaxBitRate(kbps);
    if (this.library) {
      this.library.write(MAX_BITRATE_KEY, String(kbps))
        .catch(() => this.notify('音质设置未能保存到设备'));
    }
  }

  private async confirmClearStats(): Promise<void> {
    try {
      const result = await this.getUIContext().getPromptAction().showDialog({
        title: '清除本机听歌统计？',
        message: '将清空本机保存的所有听歌记录与统计数据，不会影响服务器上的歌曲。',
        buttons: [{ text: '取消', color: this.palette.textTertiary }, { text: '清除', color: this.palette.danger }]
      });
      if (result.index === 1) {
        listeningStats.clear();
        this.notify('已清除本机听歌统计');
      }
    } catch (_) {}
  }

  private async confirmDisconnect(): Promise<void> {
    try {
      const result = await this.getUIContext().getPromptAction().showDialog({
        title: '退出当前服务器？',
        message: '退出后将停止当前播放并清除保存的登录凭据。',
        buttons: [{ text: '取消', color: this.palette.textTertiary }, { text: '退出', color: this.palette.danger }]
      });
      if (result.index === 1) { await this.disconnect(); }
    } catch (_) {}
  }

  private async stopRemotePlayback(): Promise<void> {
    await this.player.stop();
  }

  // Cold start: reuse the token kept in the system credential store so the user
  // is not asked for a password on every launch. Failures stay silent here —
  // the login form is already on screen and shows any error once the user acts.
  private async restoreSession(): Promise<void> {
    let saved: AuthSession | undefined = undefined;
    try { saved = await this.credentials.load(); }
    catch (_) { return; }
    if (!saved) { return; }
    const generation = ++this.authGeneration;
    this.connecting = true;
    this.loginStatus = '正在恢复登录…';
    try {
      const client = new NavidromeClient();
      await client.restore(saved);
      if (generation !== this.authGeneration) { return; }
      if (!(await this.adoptClient(client, generation, true))) { return; }
      this.loginStatus = '已恢复登录';
      await this.loadInitialSongs(client, generation);
      await this.startRandomPlayback(client, generation);
    } catch (error) {
      if (generation !== this.authGeneration) { return; }
      if (error instanceof SubsonicFailure && (error.code === 40 || error.code === 41)) {
        this.credentials.clear().catch(() => {});
      }
      this.loginStatus = '';
    } finally { if (generation === this.authGeneration) { this.connecting = false; } }
  }

  private async adoptClient(client: NavidromeClient, generation: number, preservePlayback: boolean = false): Promise<boolean> {
    if (generation !== this.authGeneration) { return false; }
    const identity = client.credentials();
    const samePlayingAccount = (this.current?.id.startsWith('remote:' + identity.url + ':' + identity.username + ':') ||
      this.current?.id.startsWith('radio:' + identity.url + ':' + identity.username + ':')) || false;
    if (!preservePlayback || !samePlayingAccount) { await this.stopRemotePlayback(); }
    if (generation !== this.authGeneration) { return false; }
    this.client = client;
    this.client.setMaxBitRate(this.maxBitRate);
    client.onUnauthorized = () => { if (this.client === client && this.connected) { this.disconnect(true); } };
    const session = client.credentials();
    const info = client.serverInfo();
    ++this.queryGeneration;
    this.remoteTracks = [];
    this.remoteOffset = 0;
    this.remoteQuery = '';
    this.hasMore = false;
    this.activeServerUrl = session.url;
    this.activeUsername = session.username;
    this.serverUrl = session.url;
    this.username = session.username;
    this.serverDescription = info.name + (info.version ? ' ' + info.version : '') + ' · API ' + info.protocol;
    this.connected = true;
    this.resetBackdrop();
    ++this.lyricsEpoch; this.lyricsService.clear(); this.lyricsDocument = undefined; this.lyricsTrack = '';
    this.favoriteSync.bind(client);
    this.favoriteSync.refresh().catch(() => {});
    this.resetPlaylistPicker();
    this.accountRevision++;
    this.editingAccount = false;
    this.password = '';
    this.search = '';
    this.libraryNavigation.clear(false);
    this.libraryRevision++;
    try {
      await this.library?.write('server', JSON.stringify({ url: session.url, username: session.username }));
      await this.credentials.save(session);
    } catch (_) { this.loginStatus = '已登录，但登录信息未能保存，重启后需要重新登录'; }
    return generation === this.authGeneration;
  }

  private async loadInitialSongs(client: NavidromeClient, generation: number): Promise<void> {
    try {
      const songs = await client.songs();
      if (generation !== this.authGeneration || client !== this.client) { return; }
      this.remoteTracks = songs;
      this.remoteOffset = songs.length;
      this.hasMore = songs.length === 100;
    } catch (error) {
      if (generation === this.authGeneration) {
        this.loginStatus = '已登录，歌曲索引暂未加载；可进入专辑或在全部歌曲中重试';
      }
    }
  }

  // 冷启动随机选歌（汽水音乐式）：只挑服务器返回的随机结果，覆盖面是整个曲库；
  // 服务器不支持或失败时退回已加载的前 100 首。选歌总会发生，是否出声由开关决定。
  private async startRandomPlayback(client: NavidromeClient, generation: number): Promise<void> {
    if (this.current || !this.connected) { return; }
    let tracks: Track[] = [];
    try { tracks = await client.randomSongs(); }
    catch (_) { tracks = []; }
    // 请求期间用户可能已经手动播放、切换账号或退出，别再抢播放器。
    if (generation !== this.authGeneration || this.current || client !== this.client) { return; }
    if (!tracks.length) { tracks = this.remoteTracks; }
    if (!tracks.length) { return; }
    const index = Math.floor(Math.random() * tracks.length);
    if (this.startupAutoplay) { this.start(tracks[index], tracks, index); }
    else { this.player.cue(tracks[index], tracks, index); }
  }

  private setStartupAutoplay(enabled: boolean): void {
    this.startupAutoplay = enabled;
    if (this.library) {
      this.library.write(STARTUP_AUTOPLAY_KEY, enabled ? 'true' : 'false')
        .catch(() => this.notify('设置已更新，但未能保存到设备'));
    }
  }

  // The address may omit the scheme: HTTPS is tried first, then the same host
  // over HTTP, and the address that worked is written back into the input field.
  private async openClient(): Promise<NavidromeClient> {
    let candidates: string[];
    try { candidates = serverUrlCandidates(this.serverUrl); }
    catch (error) { throw new SubsonicFailure((error as Error).message); }
    for (let index = 0; index < candidates.length; index++) {
      const client = new NavidromeClient();
      try {
        await client.connect(candidates[index], this.username, this.password);
        this.serverUrl = candidates[index];
        return client;
      } catch (error) {
        const transportFailure = error instanceof SubsonicFailure && error.code === 0;
        if (!transportFailure || index === candidates.length - 1) { throw error as Error; }
        this.loginStatus = 'HTTPS 连接失败，正在改用 HTTP 重试…';
      }
    }
    throw new SubsonicFailure('无法访问服务器，请检查网络、端口、HTTPS 证书和代理设置');
  }

  private async connect(): Promise<void> {
    if (this.connecting || this.fetching) { return; }
    const generation = ++this.authGeneration;
    this.connecting = true;
    this.loginError = '';
    this.loginStatus = '正在验证账号…';
    try {
      const client = await this.openClient();
      if (generation !== this.authGeneration) { return; }
      if (!(await this.adoptClient(client, generation))) { return; }
      this.loginStatus = '已登录，正在加载音乐库…';
      if (generation !== this.authGeneration) { return; }
      this.tab = 1;
      this.notify('登录成功，已打开音乐库');
      await this.loadInitialSongs(client, generation);
      if (generation === this.authGeneration && this.loginStatus === '已登录，正在加载音乐库…') { this.loginStatus = '已连接，可以浏览和播放你的音乐'; }
    } catch (error) {
      if (generation === this.authGeneration) {
        this.loginError = this.errorText(error as Error);
        this.loginStatus = this.connected ? '新账号未通过验证，当前连接保持不变' : '';
      }
    } finally { if (generation === this.authGeneration) { this.connecting = false; } }
  }

  private async testConnection(): Promise<void> {
    if (this.connecting) { return; }
    this.connecting = true;
    this.loginError = '';
    this.loginStatus = '正在测试连接和账号…';
    try {
      const client = await this.openClient();
      const info = client.serverInfo();
      this.loginStatus = '验证成功：' + info.name + ' · API ' + info.protocol + '；点击登录音乐库以使用';
    } catch (error) { this.loginError = this.errorText(error as Error); this.loginStatus = ''; }
    finally { this.connecting = false; }
  }

  private async disconnect(expired: boolean = false): Promise<void> {
    this.credentials.clear().catch(() => {});
    ++this.authGeneration;
    ++this.queryGeneration;
    this.connected = false;
    this.resetBackdrop();
    ++this.lyricsEpoch; this.lyricsService.clear(); this.lyricsDocument = undefined; this.lyricsTrack = '';
    this.favoriteSync.bind(undefined);
    this.resetPlaylistPicker();
    this.accountRevision++;
    this.connecting = true;
    this.fetching = false;
    await this.stopRemotePlayback();
    this.client = new NavidromeClient();
    this.remoteTracks = [];
    this.hasMore = false;
    this.activeServerUrl = '';
    this.activeUsername = '';
    this.serverDescription = '';
    this.password = '';
    this.editingAccount = true;
    this.libraryRevision++;
    this.loginStatus = expired ? '登录已失效，请重新输入密码' : '已退出 Navidrome';
    this.loginError = '';
    this.connecting = false;
  }

  private async tracksForAlbum(album: Album): Promise<Track[]> {
    if (!this.connected) { throw new SubsonicFailure('请先登录', 40); }
    try { return await this.client.albumTracks(album.remoteId); }
    catch (error) {
      if (this.connected && error instanceof SubsonicFailure && (error.code === 40 || error.code === 41)) { this.disconnect(true); }
      throw new SubsonicFailure(this.errorText(error as Error), error instanceof SubsonicFailure ? error.code : 0);
    }
  }

  private async fetchRemote(more: boolean = false): Promise<void> {
    if (!this.connected || this.fetching || this.connecting) { return; }
    this.fetching = true;
    const generation = ++this.queryGeneration;
    const query = more ? this.remoteQuery : this.search.trim();
    const offset = more ? this.remoteOffset : 0;
    try {
      const songs = await this.client.songs(query, offset);
      if (generation !== this.queryGeneration) { return; }
      this.remoteTracks = more ? this.remoteTracks.concat(songs.filter((song: Track) =>
        !this.remoteTracks.some((existing: Track) => existing.id === song.id))) : songs;
      this.remoteOffset = offset + songs.length;
      this.remoteQuery = query;
      this.hasMore = songs.length === 100;
    } catch (_) {
      this.notify('曲库加载失败，请检查网络或重新连接');
    } finally {
      if (generation === this.queryGeneration) { this.fetching = false; }
    }
  }

  @Builder
  private iconButton(icon: Resource, label: string, action: () => void, size: number = 24) {
    Button() {
      Image(icon).width(size).height(size).fillColor(this.playbackPalette.textSecondary).opacity(0.88)
    }
    .width(44).height(44).backgroundColor(Color.Transparent)
    .accessibilityText(label)
    .onClick(action)
  }

  private coverEdge(): number {
    // The page is a fixed-height pane: the artwork absorbs the leftover height
    // instead of overflowing on small screens.
    const budget = this.playerCompact() ? 350 : 366;
    return Math.max(120, Math.min(this.playerViewportWidth - 44, 480, this.playerViewportHeight - budget));
  }

  private playerCompact(): boolean { return this.playerViewportHeight < 620; }

  private modeLabel(): string { return ['列表循环', '单曲循环', '随机播放'][this.mode] || '列表循环'; }

  private onPlayerResize(height: number, width: number): void {
    if (height > 0 && Math.abs(height - this.playerViewportHeight) > 1) { this.playerViewportHeight = height; }
    if (width > 0 && Math.abs(width - this.playerViewportWidth) > 1) { this.playerViewportWidth = width; }
  }

  // Theme changes only re-derive colours from the cached seed; no cover request.
  private onDayModeChanged(): void {
    this.basePalette = paletteFor(this.dayMode);
    this.deriveBackdrop();
  }

  // The app palette is published from here, so ignore our own tinted result.
  private onPaletteChanged(): void {
    if (this.palette.tinted) { return; }
    this.basePalette = this.palette;
    this.deriveBackdrop();
  }

  private deriveBackdrop(): void {
    if (!this.backdropReady) { return; }
    const base = this.basePalette;
    const shades = this.coverTintEnabled && this.backdropSeed ? shadesFor(this.backdropSeed, this.dayMode) : neutralShades(base.background);
    this.backdropShades = shades;
    this.playbackPalette = playbackPalette(base, shades, this.dayMode);
    this.publishAppPalette(this.coverTintEnabled ? appPalette(base, shades, this.dayMode) : base);
  }

  // Apply the album tint to every page background, not only the player tab.
  // Publishing the same values again is skipped so track changes that reuse the
  // same artwork or the same derived shades do not re-render the whole library.
  private publishAppPalette(next: ThemePalette): void {
    const signature = (this.dayMode ? 'd' : 'n') + '|' + next.background + '|' +
      next.textPrimary + '|' + next.textSecondary + '|' + next.textTertiary + '|' +
      next.textMuted + '|' + next.accent + '|' + next.surface + '|' + next.divider;
    if (signature === this.publishedTintSignature) { return; }
    this.publishedTintSignature = signature;
    AppStorage.setOrCreate('palette', next);
  }

  private resetBackdrop(): void {
    this.coverColors.clear();
    this.backdropIdentity = '';
    this.backdropSeed = undefined;
    this.deriveBackdrop();
  }

  // Called on every playback publish, but only a changed artwork identity starts
  // a request. Progress, pause, lyrics and queue edits are all no-ops here.
  private syncBackdrop(): void {
    if (!this.backdropReady) { return; }
    const track = this.current;
    const scope = this.connected ? this.activeServerUrl + '|' + this.activeUsername : '';
    if (scope) { this.coverColors.bindScope(scope); }
    const identity = track ? coverIdentity(scope, track.cover, track.coverArtId, track.albumId, track.id) : '';
    if (identity === this.backdropIdentity) { return; }
    this.backdropIdentity = identity;
    if (!identity) {
      this.coverColors.cancel();
      this.backdropSeed = undefined;
      this.deriveBackdrop();
      return;
    }
    const cover = track ? track.cover : '';
    // Keep the previous background until the new seed arrives; a failure or a
    // timeout settles to the neutral theme background instead.
    this.coverColors.request(identity, cover, (color: RgbColor | undefined) => {
      if (this.backdropIdentity !== identity) { return; }
      this.backdropSeed = color;
      this.deriveBackdrop();
    });
  }

  private syncPlayerWindow(snapshot: PlaybackSnapshot): void {
    if (!snapshot.current || !snapshot.currentTarget || snapshot.currentIndex < 0) {
      this.playerWindow = [];
    } else if (snapshot.previous && snapshot.next) {
      this.playerWindow = [snapshot.previous, snapshot.currentTarget, snapshot.next];
    } else {
      this.playerWindow = [snapshot.currentTarget];
    }
  }

  private openModes(): void { this.pickerTargetTrack = undefined; this.presentPlayerSheet(true); }

  private openQueue(): void { this.presentPlayerSheet(false); }

  private onSheetVisibilityChanged(): void {
    if (!this.queueVisible) {
      if (this.pendingQueueScroll >= 0) { clearTimeout(this.pendingQueueScroll); this.pendingQueueScroll = -1; }
      this.sheetClosedAt = Date.now();
      ++this.lyricsEpoch; this.lyricsService.cancel(); this.lyricsLoading = false; this.lyricsTrack = '';
      return;
    }
    // The rows only exist after the open animation, so centre the playing track
    // once the sheet has laid out instead of scrolling into an empty list.
    if (this.showModePanel) { return; }
    this.pendingQueueScroll = setTimeout(() => {
      this.pendingQueueScroll = -1;
      this.scrollQueueToCurrent();
    }, 360);
  }

  private scrollQueueToCurrent(): void {
    if (!this.queueVisible || this.currentIndex < 0 || this.currentIndex >= this.queue.length) { return; }
    // 平滑滚动到正在播放的歌曲，长队列里也能看出位置变化。
    try { this.queueScroller.scrollToIndex(this.currentIndex, true, ScrollAlign.CENTER); }
    catch (_) { /* The list is not laid out yet; the next open retries. */ }
  }

  // Same paging as the songs list: fetch the next page and append it to the
  // queue so playback can continue past the list the queue was started from.
  private async loadMoreQueue(): Promise<void> {
    const loaded = this.remoteTracks.length;
    await this.fetchRemote(true);
    const added = this.remoteTracks.slice(loaded);
    if (added.length) { this.player.appendToQueue(added); }
  }

  private presentPlayerSheet(showOptions: boolean): void {
    if (this.pendingSheetOpen >= 0) { clearTimeout(this.pendingSheetOpen); this.pendingSheetOpen = -1; }
    // Switching the sheet content while it is open can dismiss it; close first and
    // reopen once the dismiss animation has finished.
    if (this.queueVisible && this.showModePanel !== showOptions) {
      this.queueVisible = false;
      this.showModePanel = showOptions;
      if (showOptions) { this.playerPanel = 'mode'; }
      this.sheetClosedAt = Date.now();
      this.pendingSheetOpen = setTimeout(() => { this.pendingSheetOpen = -1; this.queueVisible = true; }, 320);
      return;
    }
    this.showModePanel = showOptions;
    if (showOptions) { this.playerPanel = 'mode'; }
    const elapsed = Date.now() - this.sheetClosedAt;
    if (elapsed < 320) {
      this.pendingSheetOpen = setTimeout(() => { this.pendingSheetOpen = -1; this.queueVisible = true; }, 320 - elapsed);
    } else {
      this.queueVisible = true;
    }
  }

  private selectPlayerPanel(panel: string): void {
    this.playerPanel = panel;
    if (panel === 'playlist') { this.loadPickerPlaylists(); }
  }

  private syncSleepTicker(): void {
    const now = Date.now();
    this.sleepNow = now;
    if (this.sleepTimerEndsAt > now) {
      if (this.sleepTickTimer < 0) {
        this.sleepTickTimer = setInterval(() => {
          const tickNow = Date.now();
          this.sleepNow = tickNow;
          if (this.sleepTimerEndsAt <= tickNow && this.sleepTickTimer >= 0) {
            clearInterval(this.sleepTickTimer);
            this.sleepTickTimer = -1;
          }
        }, 15000);
      }
    } else if (this.sleepTickTimer >= 0) {
      clearInterval(this.sleepTickTimer);
      this.sleepTickTimer = -1;
    }
  }

  private sleepTimerLabel(): string {
    if (this.sleepAfterTrack) { return '播完本曲'; }
    const now = Math.max(Date.now(), this.sleepNow);
    if (this.sleepTimerEndsAt <= now) { return '关闭'; }
    return Math.max(1, Math.ceil((this.sleepTimerEndsAt - now) / 60000)) + ' 分钟';
  }

  private sleepBadge(): string {
    if (this.sleepAfterTrack) { return '本曲后停'; }
    const now = Math.max(Date.now(), this.sleepNow);
    if (this.sleepTimerEndsAt <= now) { return ''; }
    return Math.max(1, Math.ceil((this.sleepTimerEndsAt - now) / 60000)) + 'm';
  }

  private timerActive(minutes: number): boolean {
    if (minutes <= 0) { return !this.sleepAfterTrack && this.sleepTimerEndsAt <= 0; }
    return !this.sleepAfterTrack && this.sleepTimerMinutes === minutes && this.sleepTimerEndsAt > Date.now();
  }

  private applyCustomTimer(): void {
    const mins = Math.floor(Number(this.customTimerInput.trim()));
    if (!Number.isFinite(mins) || mins <= 0 || mins > 480) {
      this.notify('请输入 1 到 480 之间的分钟数');
      return;
    }
    this.player.setSleepTimer(mins);
    this.customTimerInput = '';
  }

  private filteredPlaylists(): MusicPlaylist[] {
    const query = this.pickerQuery.trim().toLowerCase();
    return query ? this.pickerPlaylists.filter((playlist: MusicPlaylist) => playlist.name.toLowerCase().includes(query)) : this.pickerPlaylists;
  }

  private resetPlaylistPicker(): void {
    ++this.pickerEpoch;
    ++this.pickerMutationEpoch;
    this.pickerTargetTrack = undefined;
    this.menuTrack = undefined;
    this.menuRemoveAction = undefined;
    this.hasMenuRemoveAction = false;
    this.trackMenuSubPanel = 'menu';
    this.pickerPlaylists = [];
    this.pickerQuery = '';
    this.pickerError = '';
    this.pickerLoading = false;
    this.pickerSaving = false;
  }

  private async loadPickerPlaylists(): Promise<void> {
    const epoch = ++this.pickerEpoch;
    // Drop the previous account's list immediately; a stale or failed response
    // must never leave old playlists visible in the picker.
    this.pickerPlaylists = [];
    this.pickerError = '';
    if (!this.connected) {
      this.pickerLoading = false;
      this.pickerError = '请先在设置中连接 Navidrome';
      return;
    }
    this.pickerLoading = true;
    try {
      const items = await this.personalSource.playlists();
      if (epoch !== this.pickerEpoch || !this.connected) { return; }
      this.pickerPlaylists = items;
    } catch (error) {
      if (epoch !== this.pickerEpoch) { return; }
      if (!(error instanceof PersonalLibraryStale)) { this.pickerError = this.errorText(error as Error); }
    } finally {
      if (epoch === this.pickerEpoch) { this.pickerLoading = false; }
    }
  }

  private pickerAccountMatches(account: string): boolean {
    const state = this.personalSource.snapshot();
    return state.connected && state.accountKey === account;
  }

  private async addCurrentToPlaylist(playlist: MusicPlaylist): Promise<void> {
    const track = this.pickerTargetTrack || this.current;
    if (!track || !track.remoteId) { this.notify('当前播放的歌曲不能加入播放列表'); return; }
    if (!this.connected) { this.notify('请先连接 Navidrome'); return; }
    if (this.pickerSaving) { return; }
    const account = this.personalSource.snapshot().accountKey;
    const epoch = ++this.pickerMutationEpoch;
    this.pickerSaving = true;
    try {
      await this.personalSource.addSongs(playlist, [track]);
      if (epoch !== this.pickerMutationEpoch || !this.pickerAccountMatches(account)) { return; }
      this.personalRevision++;
      this.pickerTargetTrack = undefined;
      this.notify('已加入「' + playlist.name + '」');
      if (this.showModePanel && (this.playerPanel === 'playlist' || this.playerPanel === 'track-menu')) { this.queueVisible = false; }
    } catch (error) {
      if (epoch === this.pickerMutationEpoch && this.pickerAccountMatches(account) && !(error instanceof PersonalLibraryStale)) {
        this.notify(this.errorText(error as Error));
      }
    } finally {
      if (epoch === this.pickerMutationEpoch && this.pickerAccountMatches(account)) { this.pickerSaving = false; }
    }
  }

  private async createPlaylistAndAdd(name: string): Promise<void> {
    const track = this.pickerTargetTrack || this.current;
    const trimmed = name.trim();
    if (!track || !track.remoteId) { this.notify('当前播放的歌曲不能加入播放列表'); return; }
    if (!this.connected) { this.notify('请先连接 Navidrome'); return; }
    if (!trimmed || this.pickerSaving) { return; }
    const account = this.personalSource.snapshot().accountKey;
    const epoch = ++this.pickerMutationEpoch;
    this.pickerSaving = true;
    try {
      const created = await this.personalSource.createPlaylist(trimmed, [track]);
      if (epoch !== this.pickerMutationEpoch || !this.pickerAccountMatches(account)) { return; }
      this.personalRevision++;
      this.pickerTargetTrack = undefined;
      this.notify('已新建「' + created.name + '」并加入歌曲');
      this.pickerQuery = '';
      if (this.showModePanel && (this.playerPanel === 'playlist' || this.playerPanel === 'track-menu')) { this.queueVisible = false; }
    } catch (error) {
      if (epoch === this.pickerMutationEpoch && this.pickerAccountMatches(account) && !(error instanceof PersonalLibraryStale)) {
        this.notify(this.errorText(error as Error));
      }
    } finally {
      if (epoch === this.pickerMutationEpoch && this.pickerAccountMatches(account)) { this.pickerSaving = false; }
    }
  }

  private openLyrics(): void {
    if (!this.current?.remoteId) { this.notify('播放歌曲后可查看歌词，直播电台不支持'); return; }
    this.presentPlayerSheet(true);
    this.playerPanel = 'lyrics';
    this.loadLyrics();
  }

  private async loadLyrics(force: boolean = false): Promise<void> {
    const track = this.current;
    if (!track?.remoteId || !this.connected) {
      ++this.lyricsEpoch; this.lyricsService.cancel(); this.lyricsTrack = ''; this.lyricsLoading = false;
      this.lyricsDocument = undefined; this.lyricsMessage = '请先连接并播放歌曲'; return;
    }
    const key = this.personalSource.snapshot().accountKey + ':' + track.id;
    if (!force && key === this.lyricsTrack) { return; }
    this.lyricsTrack = key;
    const epoch = ++this.lyricsEpoch;
    const client = this.client;
    this.lyricsDocument = undefined; this.lyricsMessage = ''; this.lyricsLoading = true;
    this.lyricsService.onStatus = (message: string) => { if (epoch === this.lyricsEpoch) { this.lyricsMessage = message; } };
    try {
      const result = await this.lyricsService.load(track, this.lyricsOptions, this.personalSource.snapshot().accountKey,
        () => client.lyrics(track, () => epoch === this.lyricsEpoch && this.connected && client === this.client), force);
      if (epoch !== this.lyricsEpoch) { return; }
      this.lyricsDocument = result;
      this.lyricsMessage = result ? '' : this.lyricsService.message();
    } catch (_) {
      if (epoch === this.lyricsEpoch) { this.lyricsMessage = '歌词暂时不可用，请重试或更换来源'; }
    } finally {
      if (epoch === this.lyricsEpoch) { this.lyricsLoading = false; }
    }
  }

  private setServerLyrics(enabled: boolean): void {
    if (enabled === this.lyricsOptions.serverEnabled) { return; }
    this.lyricsOptions = { serverEnabled: enabled };
    const value = JSON.stringify(this.lyricsOptions);
    const store = this.library;
    if (store) {
      this.settingsWrites = this.settingsWrites.catch(() => {}).then(() => store.write('lyrics_sources_v1', value));
      this.settingsWrites.catch(() => this.notify('歌词设置未能保存到设备'));
    }
    // A cached document belongs to the previous configuration.
    ++this.lyricsEpoch; this.lyricsService.clear(); this.lyricsTrack = ''; this.lyricsDocument = undefined;
    if (this.current?.remoteId && this.connected) { this.loadLyrics(); }
  }

  @Builder
  private lyricsSheet() {
    Column({ space: 12 }) {
      Row().width(36).height(4).borderRadius(2).backgroundColor(this.palette.divider).margin({ top: 8 })
      Row({ space: 12 }) {
        Column({ space: 4 }) {
          Text(this.current?.title || '歌词').fontSize(18).fontWeight(FontWeight.Medium).fontColor(this.palette.textPrimary).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.current?.artist || '').fontSize(12).fontColor(this.palette.textTertiary).maxLines(1)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        Button('完成').fontSize(12).backgroundColor(this.palette.surfaceRaised).fontColor(this.palette.textSecondary).onClick(() => { this.queueVisible = false; })
      }.width('100%')
      LyricsView({ lyrics: this.lyricsDocument, playbackPosition: this.playbackPosition, loading: this.lyricsLoading,
        message: this.lyricsMessage, onSeek: (position: number) => this.player.seek(position),
        onRetry: () => this.loadLyrics(true), onSettings: () => { this.queueVisible = false; this.openSettings(); } })
    }.width('100%').height('100%').padding({ left: 16, right: 16, bottom: 16 })
  }

  private scheduleSongsSearch(): void {
    if (this.songsSearchTimer >= 0) { clearTimeout(this.songsSearchTimer); }
    this.songsSearchTimer = setTimeout(() => {
      this.songsSearchTimer = -1;
      if (this.connected && this.search.trim() !== this.remoteQuery) { this.fetchRemote(); }
    }, 350);
  }

  private scheduleGlobalSearch(): void {
    if (this.globalSearchTimer >= 0) { clearTimeout(this.globalSearchTimer); }
    const query = this.globalSearchQuery.trim();
    if (!query) {
      this.globalSearchResult = { songs: [], albums: [], artists: [] };
      this.globalSearchError = '';
      this.globalSearchLoading = false;
      return;
    }
    this.globalSearchTimer = setTimeout(() => {
      this.globalSearchTimer = -1;
      this.runGlobalSearch(false);
    }, 350);
  }

  private saveSearchHistory(query: string): void {
    const trimmed = query.trim();
    if (!trimmed) { return; }
    const next = [trimmed].concat(this.searchHistory.filter((item: string): boolean => item !== trimmed)).slice(0, 10);
    this.searchHistory = next;
    if (this.library) {
      this.library.write(SEARCH_HISTORY_KEY, JSON.stringify(next)).catch(() => {});
    }
  }

  private clearSearchHistory(): void {
    this.searchHistory = [];
    if (this.library) {
      this.library.write(SEARCH_HISTORY_KEY, '[]').catch(() => {});
    }
  }

  private async runGlobalSearch(recordHistory: boolean): Promise<void> {
    const query = this.globalSearchQuery.trim();
    if (!query) {
      this.globalSearchResult = { songs: [], albums: [], artists: [] };
      this.globalSearchError = '';
      return;
    }
    if (!this.connected) {
      this.globalSearchError = '请先在设置中连接 Navidrome';
      return;
    }
    if (recordHistory) { this.saveSearchHistory(query); }
    const epoch = ++this.globalSearchEpoch;
    this.globalSearchLoading = true;
    this.globalSearchError = '';
    try {
      const result = await this.personalSource.searchAll(query);
      if (epoch !== this.globalSearchEpoch) { return; }
      this.globalSearchResult = result;
    } catch (error) {
      if (epoch === this.globalSearchEpoch && !(error instanceof PersonalLibraryStale)) {
        this.globalSearchError = this.errorText(error as Error);
      }
    } finally {
      if (epoch === this.globalSearchEpoch) { this.globalSearchLoading = false; }
    }
  }

  private openTrackMenu(track: Track, onRemoveFromPlaylist?: () => void): void {
    this.menuTrack = track;
    this.menuRemoveAction = onRemoveFromPlaylist;
    this.hasMenuRemoveAction = !!onRemoveFromPlaylist;
    this.trackMenuSubPanel = 'menu';
    this.pickerTargetTrack = track;
    this.presentPlayerSheet(true);
    this.playerPanel = 'track-menu';
  }

  @Builder
  private playerHeader() {
    Row({ space: 4 }) {
      this.iconButton($r('app.media.ic_menu'), '播放模式选择', () => this.openModes(), 24)
      Blank()
      this.iconButton($r('app.media.ic_search'), '搜索音乐', () => { this.openSearch(); }, 24)
    }.width('100%').height(66).padding({ left: 10, right: 14 })
  }

  @Builder
  private playerGuide() {
    // Nothing is queued yet. Render the playback page's own layout with
    // placeholder copy, so entering the tab never swaps between two shapes
    // (including while a saved session is still being restored).
    PlayerSongPage({
      title: '未在播放',
      artist: '连接 Navidrome 后开始在线听歌',
      album: '',
      cover: '',
      favorite: false,
      favoriteBusy: false,
      lyrics: undefined,
      lyricsLoading: false,
      playbackPosition: 0,
      colors: this.playbackPalette,
      modeLabel: this.modeLabel(),
      sleepBadge: this.sleepBadge(),
      playbackFailed: false,
      coverEdge: this.coverEdge(),
      bottomPadding: 98 + this.getUIContext().px2vp(this.bottomInsetPx),
      compact: this.playerCompact(),
      onFavorite: () => this.toggleFavoriteFor(undefined),
      onQueue: () => this.openQueue(),
      onLyrics: () => this.openLyrics(),
      onMode: () => this.openModes(),
      onOpenTimer: () => { this.presentPlayerSheet(true); this.selectPlayerPanel('timer'); }
    })
  }

  @Builder
  private playerPage() {
    Column() {
      if (!this.current) {
        this.playerGuide()
      } else if (this.playerWindow.length >= 3) {
        PlayerPager({
          pages: this.playerWindow,
          favorites: this.favorites, favoritePending: this.favoritePending,
          lyrics: this.lyricsDocument, lyricsLoading: this.lyricsLoading,
          playbackPosition: this.playbackPosition,
          colors: this.playbackPalette,
          modeLabel: this.modeLabel(),
          sleepBadge: this.sleepBadge(),
          playbackFailed: this.playbackFailed,
          coverEdge: this.coverEdge(),
          bottomPadding: 98 + this.getUIContext().px2vp(this.bottomInsetPx),
          compact: this.playerCompact(),
          pagingEnabled: !this.queueVisible,
          onCommit: (target: QueueTarget) => this.player.commit(target),
          onFavorite: (track: Track) => this.toggleFavoriteFor(track),
          onQueue: () => this.openQueue(),
          onLyrics: () => this.openLyrics(),
          onMode: () => this.openModes(),
          onRetry: () => this.toggle(),
          onOpenArtist: (track: Track) => this.openArtistForTrack(track),
          onOpenAlbum: (track: Track) => this.openAlbumForTrack(track),
          onOpenTimer: () => { this.presentPlayerSheet(true); this.selectPlayerPanel('timer'); },
          onResize: (height: number, width: number) => this.onPlayerResize(height, width)
        })
      } else {
        PlayerSongPage({
          label: '正在聆听',
          title: this.current?.title || '',
          artist: this.current?.artist || '',
          album: this.current?.album || '',
          cover: this.current?.cover || '',
          favorite: !!this.current && this.favorites.includes(this.current.id),
          favoriteBusy: !!this.current && this.favoritePending.includes(this.current.id),
          lyrics: this.lyricsDocument, lyricsLoading: this.lyricsLoading,
          playbackPosition: this.playbackPosition,
          colors: this.playbackPalette,
          modeLabel: this.modeLabel(),
          sleepBadge: this.sleepBadge(),
          playbackFailed: this.playbackFailed,
          coverEdge: this.coverEdge(),
          bottomPadding: 98 + this.getUIContext().px2vp(this.bottomInsetPx),
          compact: this.playerCompact(),
          onFavorite: () => this.toggleFavoriteFor(this.current),
          onQueue: () => this.openQueue(),
          onLyrics: () => this.openLyrics(),
          onMode: () => this.openModes(),
          onRetry: () => this.toggle(),
          onOpenArtist: () => this.openArtistForTrack(this.current),
          onOpenAlbum: () => this.openAlbumForTrack(this.current),
          onOpenTimer: () => { this.presentPlayerSheet(true); this.selectPlayerPanel('timer'); }
        })
      }
    }.width('100%').layoutWeight(1)
      // Measure here as well: the empty and single-song pages must derive the
      // same artwork size as the pager, otherwise the default page and the
      // playing page differ (and the cover resizes on the first transition).
      .onAreaChange((oldArea: Area, newArea: Area) => {
        this.onPlayerResize(Number(newArea.height), Number(newArea.width));
      })
  }

  private displayPosition(): number {
    return this.scrubPosition !== undefined ? this.scrubPosition : this.playbackPosition;
  }

  private bufferSliderValue(): number {
    if (!this.current || !Number.isFinite(this.duration) || this.duration <= 0 || this.bufferedAhead === undefined) { return 0; }
    return Math.max(0, Math.min(this.duration, this.displayPosition() + this.bufferedAhead));
  }

  private bufferLayerVisible(): boolean {
    return !!this.current && Number.isFinite(this.duration) && this.duration > 0 && this.bufferedAhead !== undefined;
  }

  @Builder
  private playbackProgress() {
    Column() {
      Row() {
        Text(formatTime(this.displayPosition())).fontSize(10).fontColor(this.playbackPalette.textTertiary)
          .width(48).textAlign(TextAlign.Start)
        Blank()
        Text(formatTime(this.duration)).fontSize(10).fontColor(this.playbackPalette.textTertiary)
          .width(48).textAlign(TextAlign.End)
      }.width('100%').height(14).padding({ left: 20, right: 20 }).accessibilityLevel('no')
      Stack({ alignContent: Alignment.Center }) {
        // The background slider has exactly the same size, padding, block size
        // and track thickness as the real slider, so the base track and the
        // buffered segment align with the thumb without manual track maths.
        Slider({ value: this.bufferSliderValue(), min: 0, max: Math.max(1, this.duration), step: 1, style: SliderStyle.OutSet })
          .height(26).width('100%').padding({ left: 16, right: 16 })
          .blockSize({ width: 8, height: 8 }).blockColor(Color.Transparent)
          .selectedColor(this.bufferLayerVisible() ? this.playbackPalette.bufferTrack : this.playbackPalette.progressTrack)
          .trackColor(this.playbackPalette.progressTrack).trackThickness(2)
          .hitTestBehavior(HitTestMode.None).focusable(false).accessibilityLevel('no')
        Slider({ value: this.displayPosition(), min: 0, max: Math.max(1, this.duration), step: 1000, style: SliderStyle.OutSet })
          .height(26).width('100%').padding({ left: 16, right: 16 })
          .blockSize({ width: 8, height: 8 }).blockColor(this.playbackPalette.accent)
          .selectedColor(this.playbackPalette.accent).trackColor(Color.Transparent).trackThickness(2)
          .enabled(!!this.current && !this.loading && this.duration > 0)
          .accessibilityText('播放进度 ' + formatTime(this.displayPosition()) + '，总时长 ' + formatTime(this.duration))
          .onChange((value: number, mode: SliderChangeMode) => {
            if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
              this.scrubPosition = value;
              return;
            }
            if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
              this.scrubPosition = undefined;
              // 先落到目标位置：seek 完成前快照里的位置还是旧值，否则松手会弹回再跳一次。
              this.playbackPosition = value;
              this.player.seek(value);
            }
          })
      }.width('100%').height(26)
    }.width('100%')
  }

  @Builder
  private trackRow(track: Track, index: number, tracks: Track[]) {
    Row({ space: 13 }) {
      Text(this.current?.id === track.id ? '♫' : (index + 1).toString().padStart(2, '0'))
        .fontSize(12).fontColor(this.current?.id === track.id ? this.palette.accent : this.palette.textMuted).width(22)
      CoverArt({ source: track.cover, edge: 46, radius: 8 })
      Column({ space: 6 }) {
        Text(track.title).fontSize(14).fontColor(this.current?.id === track.id ? this.palette.accent : this.palette.textPrimary)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
        Text(`${track.artist} · ${track.album}`)
          .fontSize(10).fontColor(this.palette.textTertiary).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      Text(formatTime(track.duration)).fontSize(10).fontColor(this.palette.textTertiary)
      Button({ type: ButtonType.Circle }) {
        Image($r('app.media.ic_more')).width(16).height(16).fillColor(this.palette.textMuted)
      }.width(32).height(32).backgroundColor(Color.Transparent)
        .accessibilityText('更多操作 ' + track.title)
        .onClick(() => this.openTrackMenu(track))
    }.width('100%').padding({ top: 11, bottom: 11 }).border({ width: { bottom: 0.5 }, color: this.palette.divider })
      .onClick(() => { this.start(track, tracks, index); this.queueVisible = false; this.tab = 0; })
      .accessibilityText(`播放 ${track.title}，${track.artist}`)
  }

  @Builder
  private emptyLibrary() {
    Column({ space: 16 }) {
      Image($r('app.media.ic_music')).width(44).height(44).fillColor(this.palette.textMuted).opacity(0.35)
      Text(this.search ? '没有找到匹配的音乐' : '你的音乐故事，从这里开始')
        .fontSize(17).fontColor(this.palette.textPrimary)
      Text(this.search ? '试试歌名、歌手或专辑' : '连接 Navidrome 后开始在线听歌')
        .fontSize(11).fontColor(this.palette.placeholder).textAlign(TextAlign.Center)
      if (this.search) {
        Button('清空搜索').fontSize(12).fontColor(this.palette.textSecondary).backgroundColor(this.palette.surfaceRaised)
          .onClick(() => { this.search = ''; if (this.connected) { this.fetchRemote(); } })
      } else if (!this.connected) {
        Button('连接 Navidrome').fontSize(12).fontColor(this.palette.onPrimary).linearGradient({ angle: 130, colors: [[this.palette.gradientStart, 0], [this.palette.gradientMiddle, 0.55], [this.palette.gradientEnd, 1]] })
          .onClick(() => this.openSettings())
      }
    }.width('100%').padding({ top: 64, bottom: 64 })
  }

  @Builder
  private allSongsPage() {
    this.songsPage()
  }

  @Builder
  private libraryPage() {
    LibraryHome({
      pageStack: this.libraryNavigation,
      songsScroller: this.songsScroller,
      searchScroller: this.searchScroller,
      songsLoading: this.fetching,
      currentTrackId: this.current?.id || '',
      starredAlbumIds: this.starredAlbumIds,
      favoritePending: this.favoritePending,
      onRefreshSongs: () => this.fetchRemote(),
      topInset: this.getUIContext().px2vp(this.topInsetPx),
      songsContent: (): void => { this.allSongsPage(); },
      searchContent: (): void => { this.globalSearchPage(); },
      connected: this.connected, busy: this.connecting, revision: this.libraryRevision,
      accountKey: this.activeServerUrl + '|' + this.activeUsername + ':' + this.accountRevision,
      loadAlbums: (kind: string, offset: number, size: number) => this.client.albums(kind, offset, size),
      loadAlbum: (album: Album) => this.tracksForAlbum(album),
      loadFeatured: () => this.client.randomSongs(),
      onPlay: (track: Track, tracks: Track[], index?: number) => { this.start(track, tracks, index === undefined ? -1 : index); this.tab = 0; },
      onShufflePlay: (tracks: Track[]) => { this.player.playShuffled(tracks); this.tab = 0; },
      onToggleAlbumStar: (album: Album) => { this.toggleFavoriteAlbum(album); },
      onTrackMore: (track: Track) => { this.openTrackMenu(track); },
      onConnect: () => { this.editingAccount = true; this.openSettings(); },
      onSongs: () => this.openSongs(),
      onSearch: () => this.openSearch(),
      onAuthExpired: () => { if (this.connected) { this.disconnect(true); } },
      setBackHandler: (handler: () => boolean) => { this.libraryBack = handler; }
    })
  }

  @Builder
  private globalSearchPage() {
    List({ scroller: this.searchScroller }) {
      ListItem() {
        Column({ space: 14 }) {
          Row({ space: 8 }) {
            TextInput({ placeholder: '搜索歌曲、专辑、艺术家', text: this.globalSearchQuery }).id('global-search-input').layoutWeight(1)
              .fontSize(13).fontColor(this.palette.textPrimary).caretColor(this.palette.accent)
              .placeholderColor(this.palette.placeholder).backgroundColor(this.palette.surfaceInput).borderRadius(12)
              .cancelButton({ style: CancelButtonStyle.INPUT })
              .onChange((value: string) => { this.globalSearchQuery = value; this.scheduleGlobalSearch(); })
              .onSubmit(() => { this.runGlobalSearch(true); })
            Button(this.globalSearchLoading ? '搜索中' : '搜索').fontSize(12).fontColor(this.palette.onPrimary)
              .backgroundColor(this.palette.primary).enabled(!this.globalSearchLoading)
              .onClick(() => { this.runGlobalSearch(true); })
          }.width('100%')
          if (!this.globalSearchQuery.trim() && this.searchHistory.length > 0) {
            Column({ space: 8 }) {
              Row() {
                Text('最近搜索').fontSize(12).fontColor(this.palette.textTertiary)
                Blank()
                Text('清空').fontSize(11).fontColor(this.palette.accent).onClick(() => this.clearSearchHistory())
              }.width('100%')
              Flex({ wrap: FlexWrap.Wrap }) {
                ForEach(this.searchHistory, (item: string) => {
                  Text(item).fontSize(11).fontColor(this.palette.textSecondary)
                    .padding({ left: 12, right: 12, top: 6, bottom: 6 }).borderRadius(14)
                    .backgroundColor(this.palette.surfaceRaised).margin({ right: 8, bottom: 8 })
                    .onClick(() => { this.globalSearchQuery = item; this.runGlobalSearch(true); })
                }, (item: string) => item)
              }.width('100%')
            }.width('100%')
          }
          if (this.globalSearchLoading) {
            Row() { Blank(); LoadingProgress().width(24).height(24).color(this.palette.accent); Blank() }.width('100%').padding(16)
          }
          if (this.globalSearchError) {
            Text(this.globalSearchError).fontSize(12).fontColor(this.palette.danger).width('100%')
          }
        }.width('100%').padding({ top: this.getUIContext().px2vp(this.topInsetPx) + 72, bottom: 12 })
      }
      if (this.globalSearchResult.artists.length > 0) {
        ListItem() {
          Column({ space: 10 }) {
            Text('艺术家').fontSize(15).fontWeight(FontWeight.Bold).fontColor(this.palette.textPrimary).width('100%')
            Scroll() {
              Row({ space: 12 }) {
                ForEach(this.globalSearchResult.artists, (artist: MusicArtist) => {
                  Column({ space: 6 }) {
                    CoverArt({ source: artist.cover, edge: 64, radius: 32 })
                    Text(artist.name).fontSize(11).fontColor(this.palette.textPrimary).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width(64).textAlign(TextAlign.Center)
                  }.onClick(() => { this.pushArtistDetail(artist); })
                }, (artist: MusicArtist) => artist.id)
              }
            }.scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).width('100%')
          }.width('100%').padding({ top: 8, bottom: 8 })
        }
      }
      if (this.globalSearchResult.albums.length > 0) {
        ListItem() {
          Column({ space: 10 }) {
            Text('专辑').fontSize(15).fontWeight(FontWeight.Bold).fontColor(this.palette.textPrimary).width('100%')
            Scroll() {
              Row({ space: 12 }) {
                ForEach(this.globalSearchResult.albums, (album: Album) => {
                  Column({ space: 5 }) {
                    CoverArt({ source: album.cover, edge: 88, radius: 8 })
                    Text(album.title).fontSize(12).fontColor(this.palette.textPrimary).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width(88)
                    Text(album.artist).fontSize(10).fontColor(this.palette.textTertiary).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width(88)
                  }.alignItems(HorizontalAlign.Start).onClick(() => {
                    this.pushAlbumDetail(album);
                  })
                }, (album: Album) => album.id)
              }
            }.scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).width('100%')
          }.width('100%').padding({ top: 8, bottom: 8 })
        }
      }
      if (this.globalSearchResult.songs.length > 0) {
        ListItem() {
          Text('歌曲').fontSize(15).fontWeight(FontWeight.Bold).fontColor(this.palette.textPrimary).width('100%').padding({ top: 8, bottom: 4 })
        }
        ForEach(this.globalSearchResult.songs, (track: Track, index: number) => {
          ListItem() { this.trackRow(track, index, this.globalSearchResult.songs) }
        }, (track: Track) => track.id)
      }
      if (!this.globalSearchLoading && !this.globalSearchError && this.globalSearchQuery.trim() &&
        !this.globalSearchResult.songs.length && !this.globalSearchResult.albums.length && !this.globalSearchResult.artists.length) {
        ListItem() {
          Text('没有找到匹配的歌曲、专辑或艺术家').fontSize(13).fontColor(this.palette.textTertiary).width('100%').textAlign(TextAlign.Center).padding({ top: 48 })
        }
      }
    }.id('library-search-list').width('100%').height(LayoutPolicy.matchParent)
      .padding({ left: 20, right: 20 }).contentEndOffset(84 + this.getUIContext().px2vp(this.bottomInsetPx)).scrollBar(BarState.Off)
      .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP])
      .backgroundColor(this.palette.background)
  }

  @Builder
  private songsPage() {
    // Read this.visibleTracks() directly (not via a by-value @Builder parameter):
    // ArkUI does not refresh a @Builder whose value parameter changes, so an
    // extracted parameterized builder would not re-render after "load more"/search.
    List({ scroller: this.songsScroller }) {
      ListItem() {
        Column({ space: 16 }) {
          Text(`已加载 ${this.remoteTracks.length} 首歌曲`).fontSize(11).fontColor(this.palette.textTertiary).width('100%')
          Row({ space: 8 }) {
            TextInput({ placeholder: '搜索歌曲、歌手、专辑', text: this.search }).layoutWeight(1)
              .fontSize(12).fontColor(this.palette.textPrimary).caretColor(this.palette.accent).placeholderColor(this.palette.placeholder).backgroundColor(this.palette.surfaceInput).borderRadius(12)
              .cancelButton({ style: CancelButtonStyle.INPUT })
              .onChange((value: string) => { this.search = value; this.scheduleSongsSearch(); })
              .onSubmit(() => { if (this.connected) { this.fetchRemote(); } })
            if (this.connected) {
              Button(this.fetching ? '加载中' : '搜索曲库').fontSize(10).fontColor(this.palette.accent).backgroundColor(this.palette.surfaceRaised)
                .enabled(!this.fetching).onClick(() => this.fetchRemote())
            }
          }.width('100%')
        }.width('100%').padding({ top: this.getUIContext().px2vp(this.topInsetPx) + 72, bottom: 16 })
      }
      if (!this.visibleTracks().length) {
        ListItem() { this.emptyLibrary() }
      }
      ForEach(this.visibleTracks(), (track: Track, index: number) => {
        ListItem() { this.trackRow(track, index, this.visibleTracks()) }
      }, (track: Track) => track.id)
      if (this.connected && this.hasMore) {
        ListItem() {
          Button(this.fetching ? '正在加载…' : '加载更多歌曲').fontColor(this.palette.textSecondary).fontSize(12)
            .backgroundColor(this.palette.surfaceRaised).width('100%').margin({ top: 15, bottom: 20 })
            .enabled(!this.fetching).onClick(() => this.fetchRemote(true))
        }
      }
    }.id('library-songs-list').width('100%').height(LayoutPolicy.matchParent)
      .padding({ left: 24, right: 24 }).contentEndOffset(84 + this.getUIContext().px2vp(this.bottomInsetPx)).scrollBar(BarState.Off)
      .onReachEnd(() => { if (this.connected && this.hasMore && !this.fetching) { this.fetchRemote(true); } })
      .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP])
      .backgroundColor(this.palette.background)
  }

  @Builder
  private myPage() {
    MyLibrary({ pageStack: this.myNavigation, source: this.personalSource,
      topInset: this.getUIContext().px2vp(this.topInsetPx), revision: this.libraryRevision + this.personalRevision,
      connected: this.connected, activeUsername: this.activeUsername, serverDescription: this.serverDescription,
      currentTrackId: this.current?.id || '', starredAlbumIds: this.starredAlbumIds, starredArtistIds: this.starredArtistIds,
      favoritePending: this.favoritePending,
      accountKey: this.activeServerUrl + '|' + this.activeUsername + ':' + this.accountRevision,
      settingsScroller: this.settingsScroller, settingsContent: (): void => { this.serverPage(); },
      setBackHandler: (handler: () => boolean) => { this.myBack = handler; },
      onToggleAlbumStar: (album: Album) => { this.toggleFavoriteAlbum(album); },
      onToggleArtistStar: (artist: MusicArtist) => { this.toggleFavoriteArtist(artist); },
      onShufflePlay: (tracks: Track[]) => { this.player.playShuffled(tracks); this.tab = 0; },
      onTrackMore: (track: Track, onRemove?: () => void) => { this.openTrackMenu(track, onRemove); },
      onPlay: (track: Track, queue: Track[], index?: number) => { this.start(track, queue, index === undefined ? -1 : index); this.tab = 0; }
    })
  }

  @Builder
  private bitrateChip(kbps: number, label: string) {
    Text(label).fontSize(11)
      .fontColor(this.maxBitRate === kbps ? this.palette.onPrimary : this.palette.textSecondary)
      .padding({ left: 11, right: 11, top: 6, bottom: 6 }).borderRadius(14)
      .backgroundColor(this.maxBitRate === kbps ? this.palette.primary : this.palette.glassRaised)
      .margin({ right: 8, bottom: 4 })
      .onClick(() => this.setMaxBitRatePreference(kbps))
  }

  @Builder
  private playbackSettings() {
    Column({ space: 14 }) {
      Row({ space: 12 }) {
        Column({ space: 4 }) {
          Text('启动时自动播放').fontSize(14).fontColor(this.palette.textPrimary)
          Text('随机选中一首歌后立即出声；关闭则只选中，等按下播放').fontSize(10).fontColor(this.palette.textMuted)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        Toggle({ type: ToggleType.Switch, isOn: this.startupAutoplay }).id('startup-autoplay-toggle')
          .selectedColor(this.palette.primary).onChange((value: boolean) => this.setStartupAutoplay(value))
      }.width('100%')
      Divider().color(this.palette.divider)
      Column({ space: 8 }) {
        Text('在线音质').fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.palette.textPrimary).width('100%')
        Flex({ wrap: FlexWrap.Wrap }) {
          this.bitrateChip(0, '原品质')
          this.bitrateChip(320, '320k')
          this.bitrateChip(192, '192k')
          this.bitrateChip(128, '128k')
        }.width('100%')
        Text('限制服务器转码码率；切歌后生效，原品质将直接读取源文件。').fontSize(10).fontColor(this.palette.textMuted).width('100%')
      }.width('100%')
      Divider().color(this.palette.divider)
      Text('歌词来源').fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.palette.textPrimary).width('100%')
      Row({ space: 10 }) {
        Column({ space: 3 }) {
          Text('Navidrome 服务器').fontSize(13).fontColor(this.palette.textPrimary)
          Text('读取当前曲库的内嵌或关联歌词').fontSize(10).fontColor(this.palette.textMuted)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        Toggle({ type: ToggleType.Switch, isOn: this.lyricsOptions.serverEnabled }).id('lyrics-server-toggle')
          .selectedColor(this.palette.primary).onChange((value: boolean) => this.setServerLyrics(value))
      }.width('100%')
      Text('歌词只从当前连接的服务器读取，应用不内置也不会请求任何第三方歌词服务，因此不会把歌名/歌手发送到外部。')
        .fontSize(10).fontColor(this.palette.textTertiary).lineHeight(17).width('100%')
      Divider().color(this.palette.divider)
      Row({ space: 12 }) {
        Column({ space: 3 }) {
          Text('本机听歌统计').fontSize(13).fontColor(this.palette.textPrimary)
          Text('仅保存最近 60 天的本机播放记录，从不上传').fontSize(10).fontColor(this.palette.textMuted)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        Button('清除').fontSize(11).height(30).padding({ left: 12, right: 12 })
          .fontColor(this.palette.danger).backgroundColor(this.palette.dangerSurface)
          .onClick(() => this.confirmClearStats())
      }.width('100%')
    }.width('100%').alignItems(HorizontalAlign.Start).padding(16).backgroundColor(this.palette.glassSurface).borderRadius(12)
  }

  @Builder
  private themeChip(mode: ThemeMode, label: string) {
    Text(label).fontSize(11)
      .fontColor(this.themeMode === mode ? this.palette.onPrimary : this.palette.textSecondary)
      .padding({ left: 12, right: 12, top: 6, bottom: 6 }).borderRadius(14)
      .backgroundColor(this.themeMode === mode ? this.palette.primary : this.palette.glassRaised)
      .onClick(() => this.setThemePreference(mode))
  }

  @Builder
  private serverPage() {
    Scroll(this.settingsScroller) {
      Column({ space: 18 }) {
        Column({ space: 8 }) {
          Text('音乐服务器').fontSize(20).fontWeight(FontWeight.Bold).fontColor(this.palette.textPrimary)
          Text('连接自己的 Navidrome，音乐就在那里。').fontSize(12).fontColor(this.palette.textTertiary)
        }.alignItems(HorizontalAlign.Start).width('100%').margin({ top: 0, bottom: 8 })
        Row({ space: 14 }) {
          Image($r('app.media.ic_server')).width(30).height(30).fillColor(this.palette.accent)
          Column({ space: 6 }) {
            Text(this.connected ? this.activeUsername : 'Navidrome').fontSize(19).fontWeight(FontWeight.Bold).fontColor(this.palette.textPrimary)
            Text(this.connected ? this.serverDescription : '使用 Subsonic 接口连接私人曲库').fontSize(11).fontColor(this.palette.accent)
            if (this.connected) { Text(this.activeServerUrl).fontSize(10).fontColor(this.palette.textTertiary).maxLines(2).wordBreak(WordBreak.BREAK_ALL) }
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        }.width('100%').padding(20).borderRadius(16).backgroundColor(this.palette.glassSurface)
        if (this.connected) {
          Row({ space: 10 }) {
            Button('打开曲库').layoutWeight(1).fontSize(12).fontColor(this.palette.onPrimary).backgroundColor(this.palette.primary)
              .onClick(() => { this.libraryNavigation.clear(); this.tab = 1; })
            Button('切换账号').layoutWeight(1).fontSize(12).fontColor(this.palette.accent).backgroundColor(this.palette.glassRaised)
              .enabled(!this.connecting).onClick(() => { this.editingAccount = !this.editingAccount; this.password = ''; this.loginError = ''; })
            Button('退出').fontSize(12).fontColor(this.palette.danger).backgroundColor(this.palette.dangerSurface)
              .enabled(!this.connecting).onClick(() => this.confirmDisconnect())
          }.width('100%')
        }
        if (!this.connected || this.editingAccount) {
          Column({ space: 10 }) {
            Text('服务器地址').fontSize(12).fontColor(this.palette.textSecondary)
            TextInput({ placeholder: 'https://music.example.com', text: this.serverUrl }).id('login-server').type(InputType.URL)
              .fontSize(14).fontColor(this.palette.textPrimary).caretColor(this.palette.accent).placeholderColor(this.palette.placeholder)
              .backgroundColor(this.palette.glassInput).borderRadius(12).enabled(!this.connecting)
              .cancelButton({ style: CancelButtonStyle.INPUT })
              .onChange((value: string) => { this.serverUrl = value; this.loginError = ''; })
            Text('可省略 http:// 或 https://；支持端口、反向代理子路径和末尾 /rest。').fontSize(10).fontColor(this.palette.textMuted)
            if (this.serverUrl.trim().startsWith('http://')) {
              Text('当前使用 HTTP，账号令牌和音频不会经过 TLS 加密；建议改用 HTTPS。').fontSize(10).fontColor(this.palette.warning)
            }
          }.width('100%').alignItems(HorizontalAlign.Start)
          Column({ space: 10 }) {
            Text('用户名').fontSize(12).fontColor(this.palette.textSecondary)
            TextInput({ placeholder: 'Navidrome 用户名', text: this.username }).id('login-username').fontSize(14).fontColor(this.palette.textPrimary)
              .caretColor(this.palette.accent).placeholderColor(this.palette.placeholder).backgroundColor(this.palette.glassInput).borderRadius(12)
              .cancelButton({ style: CancelButtonStyle.INPUT })
              .enabled(!this.connecting).onChange((value: string) => { this.username = value; this.loginError = ''; })
          }.width('100%').alignItems(HorizontalAlign.Start)
          Column({ space: 10 }) {
            Text('密码').fontSize(12).fontColor(this.palette.textSecondary)
            TextInput({ placeholder: '输入密码，仅用于生成本次认证令牌', text: this.password }).id('login-password').type(InputType.Password)
              .fontSize(14).fontColor(this.palette.textPrimary).caretColor(this.palette.accent).placeholderColor(this.palette.placeholder)
              .backgroundColor(this.palette.glassInput).borderRadius(12).enabled(!this.connecting)
              .cancelButton({ style: CancelButtonStyle.INPUT })
              .onChange((value: string) => { this.password = value; this.loginError = ''; })
          }.width('100%').alignItems(HorizontalAlign.Start)
          Row({ space: 10 }) {
            Button('测试连接').id('login-test').height(46).fontColor(this.palette.accent).fontSize(13)
              .backgroundColor(this.palette.glassRaised).borderRadius(12).enabled(!this.connecting).onClick(() => this.testConnection())
            Button(this.connecting ? '正在连接…' : '登录音乐库').id('login-submit').layoutWeight(1).height(46)
              .fontColor(this.palette.onPrimary).fontSize(14).fontWeight(FontWeight.Medium)
              .linearGradient({ angle: 130, colors: [[this.palette.gradientStart, 0], [this.palette.gradientMiddle, 0.55], [this.palette.gradientEnd, 1]] })
              .borderRadius(12).enabled(!this.connecting && !this.fetching).onClick(() => this.connect())
          }.width('100%')
        }
        if (this.loginStatus) { Text(this.loginStatus).fontSize(12).fontColor(this.palette.accent).width('100%') }
        if (this.loginError) { Text(this.loginError).id('login-error').fontSize(12).fontColor(this.palette.danger).lineHeight(20).width('100%') }
        Column({ space: 14 }) {
          Row({ space: 12 }) {
            Image($r('app.media.ic_settings')).width(22).height(22).fillColor(this.palette.accent)
            Column({ space: 3 }) {
              Text('外观主题').fontSize(14).fontColor(this.palette.textPrimary)
              Text('日间白色，夜间为纯黑 AMOLED').fontSize(10).fontColor(this.palette.textMuted)
            }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          }.width('100%')
          Row({ space: 8 }) {
            this.themeChip('system', '跟随系统')
            this.themeChip('day', '日间')
            this.themeChip('night', '夜间')
          }.id('theme-mode-selector').width('100%')
          Divider().color(this.palette.divider)
          Row({ space: 12 }) {
            Column({ space: 3 }) {
              Text('封面动态取色').fontSize(13).fontColor(this.palette.textPrimary)
              Text('根据正在播放的专辑封面自动调整全局配色').fontSize(10).fontColor(this.palette.textMuted)
            }.layoutWeight(1).alignItems(HorizontalAlign.Start)
            Toggle({ type: ToggleType.Switch, isOn: this.coverTintEnabled }).id('cover-tint-toggle')
              .selectedColor(this.palette.primary).onChange((value: boolean) => this.setCoverTint(value))
          }.width('100%')
        }.width('100%').alignItems(HorizontalAlign.Start).padding(16).backgroundColor(this.palette.glassSurface).borderRadius(12)
        this.playbackSettings()
        Column({ space: 10 }) {
          Row() {
            Text('关于夜鹰音乐').fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.palette.textPrimary)
            Blank()
            Text('v' + APP_VERSION).fontSize(11).fontColor(this.palette.textMuted)
          }.width('100%')
          Text('所有音乐均来自当前连接的 Navidrome 服务器，在线播放，不会下载到本地。退出登录会清除保存的令牌，并停止云端播放。')
            .fontSize(11).fontColor(this.palette.textTertiary).lineHeight(19)
          Text('导航材质：' + (this.navigationMaterial === hdsMaterial.MaterialType.IMMERSIVE ? '沉浸（实际强度由系统控制）' : '跟随系统'))
            .fontSize(10).fontColor(this.palette.textMuted)
          Button('查看隐私政策').width('100%').height(38).fontSize(12)
            .fontColor(this.palette.accent).backgroundColor(this.palette.glassRaised).borderRadius(10)
            .onClick(() => { this.privacyVisible = true; })
        }.alignItems(HorizontalAlign.Start).padding(16).backgroundColor(this.palette.glassSurface).borderRadius(12)
        Column({ space: 10 }) {
          Row({ space: 12 }) {
            Image($r('app.media.ic_person')).width(22).height(22).fillColor(this.palette.accent)
            Column({ space: 4 }) {
              Text('举报与投诉').fontSize(14).fontColor(this.palette.textPrimary)
              Text('公开受理，无需登录').fontSize(10).fontColor(this.palette.textMuted)
            }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          }.width('100%')
          Text('应用内的歌曲、歌词与电台均来自你连接的服务器。发现违法违规或侵权内容，可通过邮件举报，我们会在 3 个工作日内答复并处理。')
            .fontSize(11).fontColor(this.palette.textTertiary).lineHeight(19).width('100%')
          Text('举报邮箱：' + REPORT_EMAIL).fontSize(12).fontColor(this.palette.textSecondary).width('100%')
          Button('发送举报邮件').id('report-mail').width('100%').height(42).fontSize(13)
            .fontColor(this.palette.accent).backgroundColor(this.palette.glassRaised).borderRadius(12)
            .onClick(() => this.sendReportMail())
        }.width('100%').alignItems(HorizontalAlign.Start).padding(16).backgroundColor(this.palette.glassSurface).borderRadius(12)
      }.padding({ left: 24, right: 24, top: this.getUIContext().px2vp(this.topInsetPx) + 72, bottom: 84 + this.getUIContext().px2vp(this.bottomInsetPx) }).width('100%').constraintSize({ maxWidth: 520 })
    }.id('server-settings-scroll').width('100%').height(LayoutPolicy.matchParent).align(Alignment.Top).scrollBar(BarState.Off)
      .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP])
  }

  @Builder
  private modePanel() {
    Column({ space: 10 }) {
      Row({ space: 12 }) {
        Column({ space: 5 }) {
          Text('列表循环').fontSize(17).fontWeight(FontWeight.Medium).fontColor(this.palette.textPrimary)
          Text('按播放队列顺序，循环聆听').fontSize(11).fontColor(this.palette.textTertiary)
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        Text(this.mode === 0 ? '●' : '○').fontSize(22).fontColor(this.mode === 0 ? this.palette.accent : this.palette.textMuted)
      }.width('100%').padding(16).backgroundColor(this.mode === 0 ? this.palette.glassSelected : this.palette.glassSurface).borderRadius(12)
        .onClick(() => { this.player.setMode(0); }).accessibilityText('列表循环' + (this.mode === 0 ? '，已选择' : ''))
      Row({ space: 12 }) {
        Column({ space: 5 }) {
          Text('单曲循环').fontSize(17).fontWeight(FontWeight.Medium).fontColor(this.palette.textPrimary)
          Text('把这一首，听很多遍').fontSize(11).fontColor(this.palette.textTertiary)
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        Text(this.mode === 1 ? '●' : '○').fontSize(22).fontColor(this.mode === 1 ? this.palette.accent : this.palette.textMuted)
      }.width('100%').padding(16).backgroundColor(this.mode === 1 ? this.palette.glassSelected : this.palette.glassSurface).borderRadius(12)
        .onClick(() => { this.player.setMode(1); }).accessibilityText('单曲循环' + (this.mode === 1 ? '，已选择' : ''))
      Row({ space: 12 }) {
        Column({ space: 5 }) {
          Text('随机播放').fontSize(17).fontWeight(FontWeight.Medium).fontColor(this.palette.textPrimary)
          Text('让下一首带来一点惊喜').fontSize(11).fontColor(this.palette.textTertiary)
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        Text(this.mode === 2 ? '●' : '○').fontSize(22).fontColor(this.mode === 2 ? this.palette.accent : this.palette.textMuted)
      }.width('100%').padding(16).backgroundColor(this.mode === 2 ? this.palette.glassSelected : this.palette.glassSurface).borderRadius(12)
        .onClick(() => { this.player.setMode(2); }).accessibilityText('随机播放' + (this.mode === 2 ? '，已选择' : ''))
    }.width('100%')
  }

  @Builder
  private timerPanel() {
    Column({ space: 12 }) {
      Text('定时关闭').fontSize(13).fontColor(this.palette.textSecondary).width('100%')
      Flex({ wrap: FlexWrap.Wrap }) {
        Text('关闭').fontSize(12)
          .fontColor(this.timerActive(0) ? this.palette.onPrimary : this.palette.textSecondary)
          .padding({ left: 14, right: 14, top: 8, bottom: 8 }).borderRadius(18)
          .backgroundColor(this.timerActive(0) ? this.palette.primary : this.palette.glassRaised)
          .margin({ right: 8, bottom: 8 }).onClick(() => { this.player.setSleepTimer(0); })
        Text('播完本曲').fontSize(12)
          .fontColor(this.sleepAfterTrack ? this.palette.onPrimary : this.palette.textSecondary)
          .padding({ left: 14, right: 14, top: 8, bottom: 8 }).borderRadius(18)
          .backgroundColor(this.sleepAfterTrack ? this.palette.primary : this.palette.glassRaised)
          .margin({ right: 8, bottom: 8 }).onClick(() => { this.player.setSleepAfterTrack(true); })
        Text('15 分钟').fontSize(12)
          .fontColor(this.timerActive(15) ? this.palette.onPrimary : this.palette.textSecondary)
          .padding({ left: 14, right: 14, top: 8, bottom: 8 }).borderRadius(18)
          .backgroundColor(this.timerActive(15) ? this.palette.primary : this.palette.glassRaised)
          .margin({ right: 8, bottom: 8 }).onClick(() => { this.player.setSleepTimer(15); })
        Text('30 分钟').fontSize(12)
          .fontColor(this.timerActive(30) ? this.palette.onPrimary : this.palette.textSecondary)
          .padding({ left: 14, right: 14, top: 8, bottom: 8 }).borderRadius(18)
          .backgroundColor(this.timerActive(30) ? this.palette.primary : this.palette.glassRaised)
          .margin({ right: 8, bottom: 8 }).onClick(() => { this.player.setSleepTimer(30); })
        Text('45 分钟').fontSize(12)
          .fontColor(this.timerActive(45) ? this.palette.onPrimary : this.palette.textSecondary)
          .padding({ left: 14, right: 14, top: 8, bottom: 8 }).borderRadius(18)
          .backgroundColor(this.timerActive(45) ? this.palette.primary : this.palette.glassRaised)
          .margin({ right: 8, bottom: 8 }).onClick(() => { this.player.setSleepTimer(45); })
        Text('60 分钟').fontSize(12)
          .fontColor(this.timerActive(60) ? this.palette.onPrimary : this.palette.textSecondary)
          .padding({ left: 14, right: 14, top: 8, bottom: 8 }).borderRadius(18)
          .backgroundColor(this.timerActive(60) ? this.palette.primary : this.palette.glassRaised)
          .margin({ right: 8, bottom: 8 }).onClick(() => { this.player.setSleepTimer(60); })
      }.width('100%')
      Row({ space: 8 }) {
        TextInput({ placeholder: '自定义分钟数 (1-480)', text: this.customTimerInput }).type(InputType.Number)
          .layoutWeight(1).height(38).fontSize(12).fontColor(this.palette.textPrimary)
          .placeholderColor(this.palette.placeholder).backgroundColor(this.palette.glassInput).borderRadius(12)
          .onChange((value: string) => { this.customTimerInput = value; })
          .onSubmit(() => this.applyCustomTimer())
        Button('设定').fontSize(12).height(38).fontColor(this.palette.onPrimary).backgroundColor(this.palette.primary)
          .onClick(() => this.applyCustomTimer())
      }.width('100%')
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  private playlistPanel() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        TextInput({ placeholder: '搜索或新建播放列表', text: this.pickerQuery })
          .layoutWeight(1).fontSize(13).fontColor(this.palette.textPrimary)
          .placeholderColor(this.palette.placeholder).caretColor(this.palette.accent)
          .backgroundColor(this.palette.glassInput).borderRadius(12).enabled(!this.pickerSaving)
          .onChange((value: string) => { this.pickerQuery = value; })
        Button(this.pickerSaving ? '正在保存…' : '新建并加入').fontSize(11).fontColor(this.palette.onPrimary).height(38)
          .backgroundColor(this.palette.primary)
          .enabled(!this.pickerSaving && !!this.pickerQuery.trim() && !!this.pickerTarget()?.remoteId)
          .onClick(() => this.createPlaylistAndAdd(this.pickerQuery))
      }.width('100%')
      if (this.pickerTarget() && !this.pickerTarget()?.remoteId) {
        Text('当前选择的电台不能加入播放列表').fontSize(11).fontColor(this.palette.warning).width('100%')
      }
      if (this.pickerLoading) {
        Row() { Blank(); LoadingProgress().width(24).height(24).color(this.palette.accent); Blank() }.width('100%')
      }
      if (this.pickerError) {
        Text(this.pickerError).fontSize(12).fontColor(this.palette.danger).width('100%')
      }
      List() {
        ForEach(this.filteredPlaylists(), (playlist: MusicPlaylist) => {
          ListItem() {
            Row({ space: 12 }) {
              CoverArt({ source: playlist.cover, edge: 40, radius: 8 })
              Column({ space: 4 }) {
                Text(playlist.name).fontSize(13).fontColor(this.palette.textPrimary)
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
                Text(`${playlist.songCount} 首歌曲`).fontSize(10).fontColor(this.palette.textMuted)
              }.layoutWeight(1).alignItems(HorizontalAlign.Start)
              Image($r('app.media.ic_add')).width(18).height(18).fillColor(this.palette.accent)
            }.width('100%').padding({ top: 8, bottom: 8 })
              .opacity(this.pickerSaving ? 0.45 : 1).enabled(!this.pickerSaving)
              .onClick(() => this.addCurrentToPlaylist(playlist))
          }
        }, (playlist: MusicPlaylist) => playlist.id)
      }.layoutWeight(1).width('100%').scrollBar(BarState.Off)
    }.width('100%').layoutWeight(1)
  }

  @Builder
  private infoRow(label: string, value: string) {
    Row() {
      Text(label).fontSize(12).fontColor(this.palette.textMuted).width(78)
      Text(value || '-').fontSize(12).fontColor(this.palette.textPrimary).layoutWeight(1).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
    }.width('100%').padding({ top: 6, bottom: 6 }).border({ width: { bottom: 0.5 }, color: this.palette.divider })
  }

  private pickerTarget(): Track | undefined {
    return this.pickerTargetTrack || this.current;
  }

  private infoTarget(): Track | undefined {
    return this.playerPanel === 'track-menu' ? this.menuTrack : this.current;
  }

  private sampleSummary(track: Track | undefined): string {
    if (!track) { return ''; }
    const sr = track.samplingRate ? (track.samplingRate / 1000).toFixed(1) + ' kHz' : '';
    const bd = track.bitDepth ? String(track.bitDepth) + ' bit' : '';
    return [sr, bd].filter((part: string): boolean => !!part).join(' / ');
  }

  @Builder
  private trackInfoPanel() {
    Scroll() {
      Column({ space: 6 }) {
        if (!this.infoTarget()) {
          Text('当前没有可查看的歌曲信息').fontSize(13).fontColor(this.palette.textMuted).padding(20)
        } else {
          this.infoRow('歌曲', this.infoTarget()!.title)
          this.infoRow('歌手', this.infoTarget()!.artist)
          this.infoRow('专辑', this.infoTarget()!.album)
          if (this.infoTarget()!.year && this.infoTarget()!.year! > 0) { this.infoRow('年份', String(this.infoTarget()!.year)) }
          if (this.infoTarget()!.genre) { this.infoRow('流派', this.infoTarget()!.genre!) }
          if (this.infoTarget()!.suffix) { this.infoRow('格式', this.infoTarget()!.suffix!.toUpperCase()) }
          if (this.infoTarget()!.bitRate) { this.infoRow('码率', String(this.infoTarget()!.bitRate) + ' kbps') }
          if (this.infoTarget()!.samplingRate || this.infoTarget()!.bitDepth) {
            this.infoRow('采样', this.sampleSummary(this.infoTarget()))
          }
          if (this.infoTarget()!.size) { this.infoRow('文件大小', (this.infoTarget()!.size! / 1048576).toFixed(1) + ' MB') }
          Row({ space: 10 }) {
            if (this.infoTarget()!.album && this.infoTarget()!.album !== '在线电台') {
              Button('查看专辑').layoutWeight(1).height(36).fontSize(12).fontColor(this.palette.accent)
                .backgroundColor(this.palette.glassRaised)
                .onClick(() => { const target = this.infoTarget(); this.queueVisible = false; this.openAlbumForTrack(target); })
            }
            if (this.infoTarget()!.artist && this.infoTarget()!.artist !== '未知歌手') {
              Button('查看歌手').layoutWeight(1).height(36).fontSize(12).fontColor(this.palette.accent)
                .backgroundColor(this.palette.glassRaised)
                .onClick(() => { const target = this.infoTarget(); this.queueVisible = false; this.openArtistForTrack(target); })
            }
          }.width('100%').padding({ top: 10 })
        }
      }.width('100%')
    }.layoutWeight(1).width('100%').scrollBar(BarState.Off)
  }

  @Builder
  private trackMenuSheet() {
    Column({ space: 14 }) {
      Row().width(36).height(4).borderRadius(2).backgroundColor(this.palette.divider).margin({ top: 8 })
      if (this.trackMenuSubPanel === 'playlist') {
        Row({ space: 10 }) {
          Button() {
            Row({ space: 4 }) {
              Image($r('app.media.ic_chevron_left')).width(16).height(16).fillColor(this.palette.textSecondary)
              Text('返回').fontSize(12).fontColor(this.palette.textSecondary)
            }
          }.height(32).padding({ left: 10, right: 12 }).borderRadius(16)
            .backgroundColor(this.palette.glassRaised)
            .onClick(() => { this.trackMenuSubPanel = 'menu'; })
          Column({ space: 2 }) {
            Text('加入播放列表').fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.palette.textPrimary).maxLines(1)
            Text(this.menuTrack?.title || '').fontSize(11).fontColor(this.palette.textTertiary).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        }.width('100%')
        this.playlistPanel()
      } else if (this.trackMenuSubPanel === 'info') {
        Row({ space: 10 }) {
          Button() {
            Row({ space: 4 }) {
              Image($r('app.media.ic_chevron_left')).width(16).height(16).fillColor(this.palette.textSecondary)
              Text('返回').fontSize(12).fontColor(this.palette.textSecondary)
            }
          }.height(32).padding({ left: 10, right: 12 }).borderRadius(16)
            .backgroundColor(this.palette.glassRaised)
            .onClick(() => { this.trackMenuSubPanel = 'menu'; })
          Text('歌曲信息').fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.palette.textPrimary).layoutWeight(1)
        }.width('100%')
        this.trackInfoPanel()
      } else if (this.menuTrack) {
        Row({ space: 12 }) {
          CoverArt({ source: this.menuTrack.cover, edge: 48, radius: 10 })
          Column({ space: 4 }) {
            Text(this.menuTrack.title).fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.palette.textPrimary)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
            Text(`${this.menuTrack.artist} · ${this.menuTrack.album}`).fontSize(11).fontColor(this.palette.textTertiary)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          Button({ type: ButtonType.Circle }) {
            Image(this.favorites.includes(this.menuTrack.id) ? $r('app.media.ic_heart_filled') : $r('app.media.ic_heart'))
              .width(20).height(20)
              .fillColor(this.favorites.includes(this.menuTrack.id) ? this.palette.accent : this.palette.textSecondary)
          }.width(40).height(40)
            .backgroundColor(this.favorites.includes(this.menuTrack.id) ? this.palette.glassSelected : this.palette.glassRaised)
            .opacity(this.favoritePending.includes(this.menuTrack.id) ? 0.45 : 1)
            .enabled(!this.favoritePending.includes(this.menuTrack.id))
            .accessibilityText(this.favorites.includes(this.menuTrack.id) ? '取消收藏' : '收藏歌曲')
            .onClick(() => this.toggleFavoriteFor(this.menuTrack))
        }.width('100%')
        Divider().color(this.palette.divider).margin({ left: 4, right: 4 })
        Row({ space: 4 }) {
          Column({ space: 6 }) {
            Button({ type: ButtonType.Circle }) {
              Image($r('app.media.ic_next')).width(22).height(22).fillColor(this.palette.textPrimary)
            }.width(52).height(52).backgroundColor(this.palette.glassRaised)
              .accessibilityText('下一首播放')
              .onClick(() => {
                if (this.menuTrack) {
                  const queued = this.player.playNext(this.menuTrack);
                  this.notify(queued ? '已添加到下一首播放' : '正在播放这首歌曲');
                }
                this.queueVisible = false;
              })
            Text('下一首播放').fontSize(11).fontColor(this.palette.textSecondary).maxLines(1)
          }.layoutWeight(1)
          Column({ space: 6 }) {
            Button({ type: ButtonType.Circle }) {
              Image($r('app.media.ic_queue')).width(22).height(22).fillColor(this.palette.textPrimary)
            }.width(52).height(52).backgroundColor(this.palette.glassRaised)
              .accessibilityText('加入队列')
              .onClick(() => {
                if (this.menuTrack) {
                  const added = this.player.enqueue(this.menuTrack);
                  this.notify(added ? '已加入播放队列' : '这首歌已在播放队列中');
                }
                this.queueVisible = false;
              })
            Text('加入队列').fontSize(11).fontColor(this.palette.textSecondary).maxLines(1)
          }.layoutWeight(1)
          Column({ space: 6 }) {
            Button({ type: ButtonType.Circle }) {
              Image($r('app.media.ic_playlist_add')).width(22).height(22).fillColor(this.palette.textPrimary)
            }.width(52).height(52).backgroundColor(this.palette.glassRaised)
              .accessibilityText('加歌单')
              .onClick(() => {
                this.pickerTargetTrack = this.menuTrack;
                this.trackMenuSubPanel = 'playlist';
                this.loadPickerPlaylists();
              })
            Text('加歌单').fontSize(11).fontColor(this.palette.textSecondary).maxLines(1)
          }.layoutWeight(1)
          Column({ space: 6 }) {
            Button({ type: ButtonType.Circle }) {
              Image($r('app.media.ic_music')).width(22).height(22).fillColor(this.palette.textPrimary)
            }.width(52).height(52).backgroundColor(this.palette.glassRaised)
              .accessibilityText('歌曲信息')
              .onClick(() => { this.trackMenuSubPanel = 'info'; })
            Text('歌曲信息').fontSize(11).fontColor(this.palette.textSecondary).maxLines(1)
          }.layoutWeight(1)
        }.width('100%').padding({ top: 2 })
        Scroll() {
          Column({ space: 10 }) {
            if (this.menuTrack.album && this.menuTrack.album !== '在线电台') {
              Row({ space: 12 }) {
                Image($r('app.media.ic_album')).width(20).height(20).fillColor(this.palette.accent)
                Column({ space: 3 }) {
                  Text('查看专辑').fontSize(14).fontColor(this.palette.textPrimary)
                  Text(this.menuTrack.album).fontSize(11).fontColor(this.palette.textTertiary).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
                }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                Image($r('app.media.ic_chevron_right')).width(16).height(16).fillColor(this.palette.textMuted)
              }.width('100%').padding({ left: 16, right: 14, top: 13, bottom: 13 })
                .backgroundColor(this.palette.glassSurface).borderRadius(12)
                .onClick(() => { const target = this.menuTrack; this.queueVisible = false; this.openAlbumForTrack(target); })
            }
            if (this.menuTrack.artist && this.menuTrack.artist !== '未知歌手') {
              Row({ space: 12 }) {
                Image($r('app.media.ic_artist')).width(20).height(20).fillColor(this.palette.accent)
                Column({ space: 3 }) {
                  Text('查看歌手').fontSize(14).fontColor(this.palette.textPrimary)
                  Text(this.menuTrack.artist).fontSize(11).fontColor(this.palette.textTertiary).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
                }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                Image($r('app.media.ic_chevron_right')).width(16).height(16).fillColor(this.palette.textMuted)
              }.width('100%').padding({ left: 16, right: 14, top: 13, bottom: 13 })
                .backgroundColor(this.palette.glassSurface).borderRadius(12)
                .onClick(() => { const target = this.menuTrack; this.queueVisible = false; this.openArtistForTrack(target); })
            }
            if (this.hasMenuRemoveAction) {
              Row({ space: 12 }) {
                Image($r('app.media.ic_close')).width(18).height(18).fillColor(this.palette.danger)
                Text('从播放列表移除').fontSize(14).fontWeight(FontWeight.Medium).fontColor(this.palette.danger).layoutWeight(1)
              }.width('100%').padding({ left: 16, right: 14, top: 13, bottom: 13 })
                .backgroundColor(this.palette.dangerSurface).borderRadius(12)
                .onClick(() => { const remove = this.menuRemoveAction; this.queueVisible = false; if (remove) { remove(); } })
            }
          }.width('100%')
        }.layoutWeight(1).width('100%').scrollBar(BarState.Off)
      }
    }.padding({ left: 16, right: 16, bottom: 16 }).width('100%').height('100%')
  }

  @Builder
  private actionsSheet() {
    Column({ space: 16 }) {
      Row().width(36).height(4).borderRadius(2).backgroundColor(this.palette.divider).margin({ top: 8 })
      Row({ space: 4 }) {
        Column({ space: 6 }) {
          Button({ type: ButtonType.Circle }) {
            Image($r('app.media.ic_timer')).width(24).height(24)
              .fillColor(this.playerPanel === 'timer' ? this.palette.onPrimary : this.palette.textPrimary)
          }.width(52).height(52)
            .backgroundColor(this.playerPanel === 'timer' ? this.palette.primary : this.palette.glassRaised)
            .accessibilityText('定时关闭').onClick(() => this.selectPlayerPanel('timer'))
          Text('定时关闭').fontSize(11).fontColor(this.palette.textSecondary).maxLines(1)
          Text(this.sleepTimerLabel()).fontSize(9).fontColor(this.palette.textMuted).maxLines(1)
        }.layoutWeight(1)
        Column({ space: 6 }) {
          Button({ type: ButtonType.Circle }) {
            Image($r('app.media.ic_mode')).width(24).height(24)
              .fillColor(this.playerPanel === 'mode' ? this.palette.onPrimary : this.palette.textPrimary)
          }.width(52).height(52)
            .backgroundColor(this.playerPanel === 'mode' ? this.palette.primary : this.palette.glassRaised)
            .accessibilityText('模式切换').onClick(() => this.selectPlayerPanel('mode'))
          Text('模式切换').fontSize(11).fontColor(this.palette.textSecondary).maxLines(1)
          Text(['列表循环', '单曲循环', '随机播放'][this.mode]).fontSize(9).fontColor(this.palette.textMuted).maxLines(1)
        }.layoutWeight(1)
        Column({ space: 6 }) {
          Button({ type: ButtonType.Circle }) {
            Image($r('app.media.ic_playlist_add')).width(24).height(24)
              .fillColor(this.playerPanel === 'playlist' ? this.palette.onPrimary : this.palette.textPrimary)
          }.width(52).height(52)
            .backgroundColor(this.playerPanel === 'playlist' ? this.palette.primary : this.palette.glassRaised)
            .accessibilityText('加歌单').onClick(() => { this.pickerTargetTrack = undefined; this.selectPlayerPanel('playlist'); })
          Text('加歌单').fontSize(11).fontColor(this.palette.textSecondary).maxLines(1)
          Text('').fontSize(9).fontColor(this.palette.textMuted).maxLines(1)
        }.layoutWeight(1)
        Column({ space: 6 }) {
          Button({ type: ButtonType.Circle }) {
            Image($r('app.media.ic_music')).width(24).height(24)
              .fillColor(this.playerPanel === 'info' ? this.palette.onPrimary : this.palette.textPrimary)
          }.width(52).height(52)
            .backgroundColor(this.playerPanel === 'info' ? this.palette.primary : this.palette.glassRaised)
            .accessibilityText('歌曲信息').onClick(() => this.selectPlayerPanel('info'))
          Text('歌曲信息').fontSize(11).fontColor(this.palette.textSecondary).maxLines(1)
          Text(this.current?.suffix ? this.current.suffix.toUpperCase() : '').fontSize(9).fontColor(this.palette.textMuted).maxLines(1)
        }.layoutWeight(1)
      }.width('100%').padding({ top: 4 })
      Divider().color(this.palette.divider).margin({ left: 8, right: 8 })
      if (this.playerPanel === 'timer') {
        this.timerPanel()
      } else if (this.playerPanel === 'playlist') {
        this.playlistPanel()
      } else if (this.playerPanel === 'info') {
        this.trackInfoPanel()
      } else {
        this.modePanel()
      }
    }.padding({ left: 16, right: 16, bottom: 16 }).width('100%').height('100%')
  }

  @Builder
  private playerSheet() {
    if (this.showModePanel && this.playerPanel === 'lyrics') {
      this.lyricsSheet()
    } else if (this.showModePanel && this.playerPanel === 'track-menu') {
      this.trackMenuSheet()
    } else if (this.showModePanel) {
      this.actionsSheet()
    } else {
      this.queueSheet()
    }
  }

  @Builder
  private queueRemoveSwipe(index: number) {
    Button('移除').fontSize(12).fontColor(Color.White).backgroundColor(this.palette.danger)
      .height('100%').padding({ left: 16, right: 16 })
      .onClick(() => this.player.removeFromQueue(index))
  }

  @Builder
  private queueSheet() {
    Column({ space: 14 }) {
      Row().width(36).height(4).borderRadius(2).backgroundColor(this.palette.divider).margin({ top: 8 })
      Row({ space: 12 }) {
        Text('播放队列').fontSize(18).fontWeight(FontWeight.Medium).fontColor(this.palette.textPrimary)
        Text(`${this.queue.length} 首`).fontSize(12).fontColor(this.palette.textMuted)
        Blank()
        if (this.queue.length > 0 && this.currentIndex >= 0) {
          Text('定位').fontSize(12).fontColor(this.palette.accent).onClick(() => this.scrollQueueToCurrent())
        }
        if (this.queue.length > 0) {
          Text('清空').fontSize(12).fontColor(this.palette.danger).onClick(() => { this.player.clearQueue(); this.queueVisible = false; })
        }
      }.width('100%')
      if (!this.queue.length) {
        Text('播放歌曲后，队列会出现在这里').fontSize(13).fontColor(this.palette.textTertiary).padding(30)
      }
      List({ space: 2, scroller: this.queueScroller }) {
        ForEach(this.queue, (track: Track, index: number) => {
          ListItem() { this.trackRow(track, index, this.queue) }
            .swipeAction({ end: { builder: (): void => { this.queueRemoveSwipe(index); } } })
        }, (track: Track, index: number) => index + ':' + track.id)
        if (this.connected && this.hasMore) {
          ListItem() {
            Button(this.fetching ? '正在加载…' : '加载更多歌曲').fontColor(this.palette.textSecondary).fontSize(12)
              .backgroundColor(this.palette.surfaceRaised).width('100%').margin({ top: 14, bottom: 8 })
              .enabled(!this.fetching).onClick(() => { this.loadMoreQueue(); })
          }
        }
      }.layoutWeight(1).width('100%').scrollBar(BarState.Off)
    }.padding({ left: 16, right: 16, bottom: 16 }).height('100%').width('100%').backgroundColor(this.palette.background)
  }

  @Builder
  private privacySheet() {
    Column({ space: 14 }) {
      Row().width(36).height(4).borderRadius(2).backgroundColor(this.palette.divider).margin({ top: 8 })
      Row() {
        Text('隐私政策').fontSize(18).fontWeight(FontWeight.Medium).fontColor(this.palette.textPrimary)
        Blank()
        Button('关闭').fontSize(12).backgroundColor(this.palette.surfaceRaised).fontColor(this.palette.textSecondary)
          .onClick(() => { this.privacyVisible = false; })
      }.width('100%')
      Scroll() {
        Column({ space: 12 }) {
          Text('一、不收集个人信息').fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.palette.textPrimary)
          Text('夜鹰音乐没有自有账号系统、统计 SDK 或广告 SDK，不收集设备标识符、位置、通讯录、相册或行为画像。').fontSize(12).fontColor(this.palette.textSecondary).lineHeight(20)
          Text('二、本机存储的数据').fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.palette.textPrimary)
          Text('设备端仅保存你填写的服务器地址与用户名、外观与音质/播放设置、搜索历史及最近 60 天的本地听歌统计；不保存明文密码、不缓存音频文件或带认证参数的地址。').fontSize(12).fontColor(this.palette.textSecondary).lineHeight(20)
          Text('三、网络请求范围').fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.palette.textPrimary)
          Text('所有曲库、音频流、封面、收藏、歌单与歌词请求均只发往你自己设置的 Navidrome 服务器；应用不连接任何第三方歌词或统计服务。').fontSize(12).fontColor(this.palette.textSecondary).lineHeight(20)
          Text('四、联系邮箱').fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.palette.textPrimary)
          Text(REPORT_EMAIL).fontSize(12).fontColor(this.palette.accent)
        }.width('100%').alignItems(HorizontalAlign.Start).padding({ bottom: 16 })
      }.layoutWeight(1).width('100%').scrollBar(BarState.Off)
    }.width('100%').height('100%').padding({ left: 20, right: 20, bottom: 16 }).backgroundColor(this.palette.background)
  }

  private playbackProgressPercent(): number {
    if (!this.current || !Number.isFinite(this.duration) || this.duration <= 0) { return 0; }
    return Math.max(0, Math.min(100, (this.displayPosition() / this.duration) * 100));
  }

  @Builder
  private playbackTab() {
    PlaybackTabButton({
      selected: this.tab === 0,
      playing: this.playing,
      loading: this.loading,
      hasTrack: !!this.current,
      progress: this.playbackProgressPercent(),
      onTouchStart: () => this.playbackTabIntent.beginGesture(this.tab),
      onTouchCancel: () => this.playbackTabIntent.cancelGesture(),
      onPress: () => {
        if (this.playbackTabIntent.shouldToggle(this.tab)) { this.toggle(); }
        else { this.tab = 0; }
      }
    })
  }

  @Builder
  private mainTabs() {
    HdsTabs({
      barPosition: BarPosition.End,
      index: pageToTabIndex(this.tab),
      controller: this.tabsController
    }) {
      TabContent() {
        Column() {
          this.libraryPage()
        }.width('100%').height('100%')
      }.tabBar(BottomTabBarStyle.of($r('app.media.ic_library_tabs'), '曲库')
        .id('nav-library')
        .iconStyle({ selectedColor: this.palette.accent, unselectedColor: this.palette.navUnselected })
        .labelStyle({ selectedColor: this.palette.accent, unselectedColor: this.palette.navUnselected, font: { size: 12, weight: FontWeight.Medium } }))
      TabContent() {
        Stack({ alignContent: Alignment.Bottom }) {
          // Full-bleed backdrop: it starts under the status bar and reaches the
          // floating capsule, not just the artwork area.
          PlayerBackdrop({ shades: this.backdropShades })
          Column() {
            this.playerHeader()
            this.playerPage()
          }.width('100%').height('100%')
            .padding({ top: this.getUIContext().px2vp(this.topInsetPx) })
          // Keep only the progress control above the capsule, not a full-width opaque footer.
          Column() {
            this.playbackProgress()
          }.width('100%').margin({ bottom: 60 + this.getUIContext().px2vp(this.bottomInsetPx) }).backgroundColor(Color.Transparent)
        }.width('100%').height('100%')
          .backgroundColor(this.backdropShades.bottom)
      }.tabBar(this.playbackTab())
      TabContent() {
        Column() {
          this.myPage()
        }.width('100%').height('100%')
      }.tabBar(BottomTabBarStyle.of($r('app.media.ic_person'), '我的')
        .id('nav-mine')
        .iconStyle({ selectedColor: this.palette.accent, unselectedColor: this.palette.navUnselected })
        .labelStyle({ selectedColor: this.palette.accent, unselectedColor: this.palette.navUnselected, font: { size: 12, weight: FontWeight.Medium } }))
    }.id('main-tabs').width('100%').layoutWeight(1)
      .barMode(BarMode.Fixed).barHeight(56).barOverlap(true).vertical(false)
      .divider({ mode: DividerMode.NONE })
      .scrollable(false).animationDuration(260)
      .barFloatingStyle({
        barWidth: { smallWidth: 244, mediumWidth: 244, largeWidth: 244 },
        barSideMargin: 16,
        barBottomMargin: this.getUIContext().px2vp(this.bottomInsetPx),
        gradientMask: { maskColor: Color.Transparent, maskHeight: 0 },
        systemMaterialEffect: {
          materialType: this.navigationMaterial,
          materialLevel: hdsMaterial.MaterialLevel.ADAPTIVE
        }
      })
      .onContentWillChange((currentIndex: number, comingIndex: number): boolean => {
        this.playbackTabIntent.beforePageChange(tabIndexToPage(currentIndex), tabIndexToPage(comingIndex));
        return true;
      })
      .onChange((index: number) => {
        this.tab = tabIndexToPage(index);
        if (this.tab === 0 && this.connected) { this.favoriteSync.refresh().catch(() => {}); }
        if (this.tab === 1) { listeningStats.refreshIfDayChanged(); }
      })
  }

  build() {
    Stack() {
      Column() {
        // Recreate the HDS tab bar when the theme flips. HDS caches tabBar styles
        // for the component lifetime, so without a new subtree the day/night
        // icon and label colors would not update until the app restarts.
        if (this.dayMode) {
          this.mainTabs()
        } else {
          this.mainTabs()
        }
      }.width('100%').height('100%')
        .bindSheet($$this.privacyVisible, this.privacySheet(), { height: '75%', showClose: false, backgroundColor: this.palette.background })
    }.width('100%').height('100%').backgroundColor(this.palette.background)
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      .bindSheet($$this.queueVisible, this.playerSheet(), { height: this.showModePanel && this.playerPanel === 'lyrics' ? '85%' : this.showModePanel ? '58%' : '65%', showClose: false, backgroundColor: this.palette.background })
  }
}


