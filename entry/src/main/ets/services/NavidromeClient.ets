import { http } from '@kit.NetworkKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';
import { Track, SubsonicResult, SubsonicSong } from '../model/Track';
import { Album, AuthSession, ServerInfo, SubsonicAlbum } from '../model/Library';
import { MusicArtist, MusicGenre, MusicPlaylist, RadioStation, FavoriteLibrary, PlaylistDetail, GlobalSearchResult, SubsonicArtist, SubsonicArtistIndex, SubsonicPlaylist, SubsonicGenre, SubsonicRadio } from '../model/PersonalLibrary';
import { ServerLyrics } from '../model/Lyrics';
import { FavoritesBackend } from './ServerFavorites';
import { normalizeServerUrl } from '../utils/MusicUtils';

export class SubsonicFailure extends Error {
  code: number;
  constructor(message: string, code: number = 0) {
    super(message);
    this.code = code;
  }
}

class ResponseCacheEntry {
  expiresAt: number;
  value: Object;

  constructor(expiresAt: number, value: Object) {
    this.expiresAt = expiresAt;
    this.value = value;
  }
}

export class NavidromeClient implements FavoritesBackend {
  onUnauthorized: () => void = () => {};
  private session: AuthSession | undefined = undefined;
  private info: ServerInfo = { name: 'Navidrome', version: '', protocol: '1.16.1' };
  private responseCache: Map<string, ResponseCacheEntry> = new Map();
  private pendingRequests: Map<string, Promise<Object>> = new Map();
  private readonly maxCacheEntries: number = 80;
  private cacheGeneration: number = 0;
  private maxBitRate: number = 0;

  setMaxBitRate(kbps: number): void {
    const next = [0, 128, 192, 320].includes(kbps) ? kbps : 0;
    if (next === this.maxBitRate) { return; }
    this.maxBitRate = next;
    this.clearResponseCache();
  }

  getMaxBitRate(): number { return this.maxBitRate; }

  streamUri(track: Track): string {
    if (!track.remoteId || !this.session) { return track.uri; }
    if (track.id !== this.accountTrackPrefix() + track.remoteId) { return track.uri; }
    const streamQuery = `id=${encodeURIComponent(track.remoteId)}${this.maxBitRate > 0 ? '&maxBitRate=' + String(this.maxBitRate) : ''}`;
    return this.endpoint('stream', streamQuery);
  }

  private async cached<T extends Object>(key: string, ttlMs: number, loader: () => Promise<T>): Promise<T> {
    const now = Date.now();
    const cached = this.responseCache.get(key);
    if (cached && cached.expiresAt > now) { return cached.value as T; }
    if (cached) { this.responseCache.delete(key); }
    const pending = this.pendingRequests.get(key);
    if (pending) { return await pending as T; }
    const generation = this.cacheGeneration;
    const request = loader() as Promise<Object>;
    this.pendingRequests.set(key, request);
    try {
      const value = await request;
      if (generation === this.cacheGeneration && this.responseCache.size >= this.maxCacheEntries) {
        const oldestKey: string | undefined = this.responseCache.keys().next().value as string | undefined;
        if (oldestKey !== undefined) { this.responseCache.delete(oldestKey); }
      }
      if (generation === this.cacheGeneration) { this.responseCache.set(key, new ResponseCacheEntry(Date.now() + ttlMs, value)); }
      return value as T;
    } finally { if (this.pendingRequests.get(key) === request) { this.pendingRequests.delete(key); } }
  }

  private clearResponseCache(): void {
    this.cacheGeneration++;
    this.responseCache.clear();
    this.pendingRequests.clear();
  }

  async connect(url: string, username: string, password: string): Promise<void> {
    this.clearResponseCache();
    let base: string;
    try { base = normalizeServerUrl(url); }
    catch (_) { throw new SubsonicFailure('请填写完整的 http:// 或 https:// 服务器根地址，不要包含查询参数'); }
    if (!username.trim() || !password) { throw new SubsonicFailure('请填写用户名和密码'); }
    const salt = this.hex((await cryptoFramework.createRandom().generateRandom(16)).data);
    const digest = cryptoFramework.createMd('MD5');
    await digest.update({ data: new util.TextEncoder().encodeInto(password + salt) });
    this.session = { url: base, username: username.trim(), token: this.hex((await digest.digest()).data), salt, protocol: '1.16.1' };
    await this.ping();
  }

  async restore(session: AuthSession): Promise<void> {
    this.clearResponseCache();
    if (typeof session.url !== 'string' || typeof session.username !== 'string' || !session.username ||
      !/^[a-f0-9]{32}$/i.test(session.token) || !/^[a-f0-9]{32}$/i.test(session.salt)) {
      throw new SubsonicFailure('保存的登录信息无效，请重新登录', 40);
    }
    let url: string;
    try { url = normalizeServerUrl(session.url); }
    catch (_) { throw new SubsonicFailure('保存的服务器地址无效，请重新登录', 40); }
    this.session = { url, username: session.username, token: session.token,
      salt: session.salt, protocol: typeof session.protocol === 'string' && /^\d+\.\d+\.\d+$/.test(session.protocol) ? session.protocol : '1.16.1' };
    await this.ping();
  }

  credentials(): AuthSession {
    if (!this.session) { throw new SubsonicFailure('请先连接 Navidrome', 40); }
    return { url: this.session.url, username: this.session.username, token: this.session.token,
      salt: this.session.salt, protocol: this.session.protocol };
  }

  serverInfo(): ServerInfo { return this.info; }

  async ping(): Promise<void> {
    const result = await this.request('ping');
    this.info = { name: result.type || 'Subsonic', version: result.serverVersion || '', protocol: result.version || '1.16.1' };
  }

  async songs(query: string = '', offset: number = 0): Promise<Track[]> {
    const result = await this.request('search3', `query=${encodeURIComponent(query)}&songCount=100&songOffset=${offset}&artistCount=0&albumCount=0`);
    return (result.searchResult3?.song ?? []).map((song: SubsonicSong): Track => this.song(song));
  }

  async albums(kind: string, offset: number = 0, size: number = 16): Promise<Album[]> {
    if (!['recent', 'frequent', 'newest', 'random', 'alphabeticalByName', 'starred'].includes(kind)) {
      throw new SubsonicFailure('不支持的专辑分类');
    }
    const safeSize = Math.min(100, Math.max(1, size));
    const safeOffset = Math.max(0, offset);
    return this.cached(`albums:${kind}:${safeOffset}:${safeSize}`, 60_000, async (): Promise<Album[]> => {
      const result = await this.request('getAlbumList2', `type=${kind}&size=${safeSize}&offset=${safeOffset}`);
      return (result.albumList2?.album ?? []).map((album: SubsonicAlbum): Album => this.album(album));
    });
  }

  async albumTracks(id: string): Promise<Track[]> {
    return this.cached(`albumTracks:${id}`, 5 * 60_000, async (): Promise<Track[]> => {
      const result = await this.request('getAlbum', `id=${encodeURIComponent(id)}`);
      return (result.album?.song ?? []).map((song: SubsonicSong): Track => this.song(song));
    });
  }

  async randomSongs(): Promise<Track[]> {
    return this.cached('randomSongs:10', 10 * 60_000, async (): Promise<Track[]> => {
      const result = await this.request('getRandomSongs', 'size=10');
      return (result.randomSongs?.song ?? []).map((song: SubsonicSong): Track => this.song(song));
    });
  }

  // 随机播放补队列用：每次都要新的随机结果，不能命中首页轮播的响应缓存。
  async randomSongsBatch(size: number = 20): Promise<Track[]> {
    const safeSize = Math.min(100, Math.max(1, Math.floor(size)));
    const result = await this.request('getRandomSongs', 'size=' + String(safeSize));
    return (result.randomSongs?.song ?? []).map((song: SubsonicSong): Track => this.song(song));
  }

  accountPrefix(kind: string): string {
    const session = this.credentials();
    return `${kind}:${session.url}:${session.username}:`;
  }

  accountTrackPrefix(): string { return this.accountPrefix('remote'); }

  invalidateLibraryCache(): void { this.clearResponseCache(); }

  async searchAlbums(query: string, offset: number = 0): Promise<Album[]> {
    const result = await this.request('search3', `query=${encodeURIComponent(query)}&songCount=0&artistCount=0&albumCount=24&albumOffset=${Math.max(0, offset)}`);
    return (result.searchResult3?.album ?? []).map((album: SubsonicAlbum): Album => this.album(album));
  }

  async searchAll(query: string): Promise<GlobalSearchResult> {
    const trimmed = query.trim();
    if (!trimmed) { return { songs: [], albums: [], artists: [] }; }
    const result = await this.request('search3', `query=${encodeURIComponent(trimmed)}&songCount=30&albumCount=12&artistCount=12`);
    return {
      songs: (result.searchResult3?.song ?? []).map((song: SubsonicSong): Track => this.song(song)),
      albums: (result.searchResult3?.album ?? []).map((album: SubsonicAlbum): Album => this.album(album)),
      artists: (result.searchResult3?.artist ?? []).map((artist: SubsonicArtist): MusicArtist => this.artist(artist))
    };
  }

  async artists(): Promise<MusicArtist[]> {
    return this.cached('artists', 60_000, async (): Promise<MusicArtist[]> => {
      const result = await this.request('getArtists');
      const artists: MusicArtist[] = [];
      (result.artists?.index ?? []).forEach((index: SubsonicArtistIndex) => {
        (index.artist ?? []).forEach((artist: SubsonicArtist) => artists.push(this.artist(artist)));
      });
      return artists;
    });
  }

  async artistAlbums(id: string): Promise<Album[]> {
    return this.cached(`artist:${id}`, 60_000, async (): Promise<Album[]> => {
      const result = await this.request('getArtist', `id=${encodeURIComponent(id)}`);
      return (result.artist?.album ?? []).map((album: SubsonicAlbum): Album => this.album(album));
    });
  }

  async genres(): Promise<MusicGenre[]> {
    return this.cached('genres', 60_000, async (): Promise<MusicGenre[]> => {
      const result = await this.request('getGenres');
      return (result.genres?.genre ?? []).filter((genre: SubsonicGenre) => !!genre.value)
        .map((genre: SubsonicGenre): MusicGenre => ({ name: genre.value, songCount: genre.songCount || 0, albumCount: genre.albumCount || 0 }));
    });
  }

  async genreSongs(name: string, offset: number = 0): Promise<Track[]> {
    const result = await this.request('getSongsByGenre', `genre=${encodeURIComponent(name)}&count=100&offset=${Math.max(0, offset)}`);
    return (result.songsByGenre?.song ?? []).map((song: SubsonicSong): Track => this.song(song));
  }

  async starred(): Promise<FavoriteLibrary> {
    const result = await this.request('getStarred2');
    return {
      songs: (result.starred2?.song ?? []).map((song: SubsonicSong): Track => this.song(song)),
      albums: (result.starred2?.album ?? []).map((album: SubsonicAlbum): Album => this.album(album)),
      artists: (result.starred2?.artist ?? []).map((artist: SubsonicArtist): MusicArtist => this.artist(artist)),
      warning: ''
    };
  }

  async lyrics(track: Track, active: () => boolean = () => true): Promise<ServerLyrics> {
    if (!track.remoteId || track.id !== this.accountTrackPrefix() + track.remoteId) { throw new SubsonicFailure('歌曲账号已切换'); }
    try {
      const result = await this.request('getLyricsBySongId', 'id=' + encodeURIComponent(track.remoteId), true, 5000);
      const structured = Array.isArray(result.lyricsList?.structuredLyrics) ? result.lyricsList!.structuredLyrics! : [];
      if (structured.length) { return { structured, text: '' }; }
    } catch (error) {
      if (error instanceof SubsonicFailure && (error.code === 40 || error.code === 41)) { throw error; }
    }
    if (!active()) { return { structured: [], text: '' }; }
    const legacy = await this.request('getLyrics', 'artist=' + encodeURIComponent(track.artist) + '&title=' + encodeURIComponent(track.title), true, 5000);
    return { structured: [], text: legacy.lyrics?.value || '' };
  }

  async setSongStar(track: Track, starred: boolean): Promise<void> {
    if (!track.remoteId || track.id !== this.accountTrackPrefix() + track.remoteId) {
      throw new SubsonicFailure('只能修改当前账号服务器中的歌曲收藏');
    }
    await this.request(starred ? 'star' : 'unstar', 'id=' + encodeURIComponent(track.remoteId));
    this.clearResponseCache();
  }

  async setAlbumStar(album: Album, starred: boolean): Promise<void> {
    if (!album.remoteId || album.id !== this.accountPrefix('album') + album.remoteId) {
      throw new SubsonicFailure('只能修改当前账号服务器中的专辑收藏');
    }
    await this.request(starred ? 'star' : 'unstar', 'albumId=' + encodeURIComponent(album.remoteId));
    this.clearResponseCache();
  }

  async setArtistStar(artist: MusicArtist, starred: boolean): Promise<void> {
    if (!artist.remoteId || artist.id !== this.accountPrefix('artist') + artist.remoteId) {
      throw new SubsonicFailure('只能修改当前账号服务器中的艺术家收藏');
    }
    await this.request(starred ? 'star' : 'unstar', 'artistId=' + encodeURIComponent(artist.remoteId));
    this.clearResponseCache();
  }

  async playlists(): Promise<MusicPlaylist[]> {
    return this.cached('playlists', 30_000, async (): Promise<MusicPlaylist[]> => {
      const result = await this.request('getPlaylists');
      return (result.playlists?.playlist ?? []).map((playlist: SubsonicPlaylist): MusicPlaylist => this.playlistItem(playlist));
    });
  }

  async playlist(id: string): Promise<PlaylistDetail> {
    const result = await this.request('getPlaylist', `id=${encodeURIComponent(id)}`);
    if (!result.playlist) { throw new SubsonicFailure('播放列表已经不存在', 70); }
    return { playlist: this.playlistItem(result.playlist), tracks: (result.playlist.entry ?? []).map((song: SubsonicSong): Track => this.song(song)) };
  }

  async createPlaylist(name: string, songIds: string[] = []): Promise<MusicPlaylist> {
    if (!name.trim()) { throw new SubsonicFailure('请填写播放列表名称'); }
    const songs = songIds.map((id: string) => `&songId=${encodeURIComponent(id)}`).join('');
    const result = await this.request('createPlaylist', `name=${encodeURIComponent(name.trim())}${songs}`);
    if (!result.playlist) { throw new SubsonicFailure('服务器没有返回新建的播放列表，请刷新列表确认后再操作'); }
    this.clearResponseCache();
    const playlist = this.playlistItem(result.playlist);
    playlist.owner = result.playlist.owner || this.credentials().username;
    return playlist;
  }

  async addPlaylistSongs(id: string, songIds: string[]): Promise<void> {
    if (!songIds.length) { throw new SubsonicFailure('请先选择歌曲'); }
    await this.request('updatePlaylist', `playlistId=${encodeURIComponent(id)}${songIds.map((song: string) => `&songIdToAdd=${encodeURIComponent(song)}`).join('')}`);
    this.clearResponseCache();
  }

  async removePlaylistSongs(id: string, songIndices: number[]): Promise<void> {
    const valid = songIndices.filter((index: number): boolean => Number.isInteger(index) && index >= 0)
      .sort((a: number, b: number): number => b - a);
    if (!valid.length) { throw new SubsonicFailure('请选择要移除的歌曲'); }
    const removals = valid.map((index: number): string => `&songIndexToRemove=${String(index)}`).join('');
    await this.request('updatePlaylist', `playlistId=${encodeURIComponent(id)}${removals}`);
    this.clearResponseCache();
  }

  async renamePlaylist(id: string, name: string): Promise<void> {
    if (!name.trim()) { throw new SubsonicFailure('请填写播放列表名称'); }
    await this.request('updatePlaylist', `playlistId=${encodeURIComponent(id)}&name=${encodeURIComponent(name.trim())}`);
    this.clearResponseCache();
  }

  async deletePlaylist(id: string): Promise<void> {
    await this.request('deletePlaylist', `id=${encodeURIComponent(id)}`);
    this.clearResponseCache();
  }

  async radios(): Promise<RadioStation[]> {
    return this.cached('radios', 60_000, async (): Promise<RadioStation[]> => {
      const result = await this.request('getInternetRadioStations');
      return (result.internetRadioStations?.internetRadioStation ?? []).map((radio: SubsonicRadio): RadioStation => ({
        id: radio.id, name: radio.name || '未命名电台', streamUrl: radio.streamUrl || '', homePageUrl: radio.homePageUrl || ''
      }));
    });
  }

  private artist(artist: SubsonicArtist): MusicArtist {
    const session = this.credentials();
    return { id: `artist:${session.url}:${session.username}:${artist.id}`, remoteId: artist.id,
      name: artist.name || '未知艺术家', cover: artist.coverArt ? this.endpoint('getCoverArt', `id=${encodeURIComponent(artist.coverArt)}&size=400`) : '',
      albumCount: artist.albumCount || artist.album?.length || 0 };
  }

  private playlistItem(playlist: SubsonicPlaylist): MusicPlaylist {
    const session = this.credentials();
    return { id: `playlist:${session.url}:${session.username}:${playlist.id}`, remoteId: playlist.id,
      name: playlist.name || '未命名播放列表', owner: playlist.owner || '', comment: playlist.comment || '',
      cover: playlist.coverArt ? this.endpoint('getCoverArt', `id=${encodeURIComponent(playlist.coverArt)}&size=400`) : '',
      songCount: playlist.songCount ?? playlist.entry?.length ?? 0,
      duration: (playlist.duration || (playlist.entry ?? []).reduce((sum: number, song: SubsonicSong) => sum + (song.duration || 0), 0)) * 1000 };
  }

  async scrobble(track: Track, submission: boolean): Promise<void> {
    if (!track.remoteId) { return; }
    await this.request('scrobble', `id=${encodeURIComponent(track.remoteId)}&submission=${submission ? 'true' : 'false'}`);
  }

  // Rebuild URLs with the currently authenticated session, never with persisted tokens.
  trackFromMetadata(song: SubsonicSong): Track { return this.song(song); }

  private song(song: SubsonicSong): Track {
    const session = this.credentials();
    const streamQuery = `id=${encodeURIComponent(song.id)}${this.maxBitRate > 0 ? '&maxBitRate=' + String(this.maxBitRate) : ''}`;
    return {
      id: `remote:${session.url}:${session.username}:${song.id}`, remoteId: song.id, albumId: song.albumId, artistId: song.artistId, coverArtId: song.coverArt,
      title: song.title, artist: song.artist || '未知歌手', album: song.album || '未知专辑',
      duration: (song.duration || 0) * 1000, year: song.year || 0, genre: song.genre || '',
      suffix: song.suffix, bitRate: song.bitRate, size: song.size, samplingRate: song.samplingRate, bitDepth: song.bitDepth,
      uri: this.endpoint('stream', streamQuery),
      cover: song.coverArt ? this.endpoint('getCoverArt', `id=${encodeURIComponent(song.coverArt)}&size=600`) : ''
    };
  }

  private album(album: SubsonicAlbum): Album {
    const session = this.credentials();
    return { id: `album:${session.url}:${session.username}:${album.id}`, remoteId: album.id,
      title: album.name || album.title || '未命名专辑', artist: album.artist || '未知歌手',
      cover: album.coverArt ? this.endpoint('getCoverArt', `id=${encodeURIComponent(album.coverArt)}&size=500`) : '',
      duration: (album.duration || 0) * 1000, songCount: album.songCount || 0, year: album.year || 0 };
  }

  private hex(bytes: Uint8Array): string {
    return Array.from(bytes).map((value: number) => value.toString(16).padStart(2, '0')).join('');
  }

  private endpoint(method: string, query: string = ''): string {
    const s = this.credentials();
    return `${s.url}/rest/${method}.view?u=${encodeURIComponent(s.username)}&t=${s.token}&s=${s.salt}&v=${s.protocol}&c=SimplePlayer&f=json${query ? '&' + query : ''}`;
  }

  private async request(method: string, query: string = '', negotiate: boolean = true, timeoutMs: number = 20000): Promise<SubsonicResult> {
    const request = http.createHttp();
    try {
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET, expectDataType: http.HttpDataType.STRING, usingCache: false,
        connectTimeout: Math.min(10000, timeoutMs), readTimeout: timeoutMs
      };
      if (method === 'getLyricsBySongId' || method === 'getLyrics') { options.maxLimit = 256 * 1024; options.usingCache = false; }
      const response = await request.request(this.endpoint(method, query), options);
      if (response.responseCode === 401) {
        this.onUnauthorized();
        throw new SubsonicFailure('认证失败，请检查用户名、密码或反向代理权限', 40);
      }
      if (response.responseCode === 403) { throw new SubsonicFailure('此账号或代理规则不允许访问该资源', 50); }
      if (response.responseCode !== 200) { throw new SubsonicFailure(`服务器返回 HTTP ${response.responseCode}，请检查服务器地址和代理路径`); }
      let envelope: Record<string, SubsonicResult>;
      try { envelope = JSON.parse(response.result as string) as Record<string, SubsonicResult>; }
      catch (_) { throw new SubsonicFailure('服务器未返回 Subsonic JSON，请检查地址是否指向 Navidrome 而非登录网页'); }
      const result = envelope['subsonic-response'];
      if (!result) { throw new SubsonicFailure('无效的 Subsonic 响应，请检查服务器地址'); }
      if (result.status !== 'ok') {
        const code = result.error?.code || 0;
        if (code === 30 && negotiate && result.version && /^\d+\.\d+\.\d+$/.test(result.version) && this.session && result.version !== this.session.protocol) {
          this.session.protocol = result.version;
          return await this.request(method, query, false, timeoutMs);
        }
        if (code === 40 || code === 41) { this.onUnauthorized(); throw new SubsonicFailure('用户名或密码错误，或登录凭据已经失效', code); }
        if (code === 50) { throw new SubsonicFailure('此账号没有访问该资源的权限', code); }
        if (code === 70) { throw new SubsonicFailure('该歌曲或专辑已不存在，请刷新曲库', code); }
        if (code === 20 || code === 30) { throw new SubsonicFailure('服务器协议版本不兼容，请更新 Navidrome', code); }
        throw new SubsonicFailure(`Subsonic 请求失败（${code}）`, code);
      }
      return result;
    } catch (error) {
      if (error instanceof SubsonicFailure) { throw error; }
      // Never forward native errors or response bodies: they can contain token-bearing URLs.
      throw new SubsonicFailure('无法访问服务器，请检查网络、端口、HTTPS 证书和代理设置');
    } finally { request.destroy(); }
  }
}
