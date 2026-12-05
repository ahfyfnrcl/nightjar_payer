import { Album } from '../model/Library';
import { Track } from '../model/Track';
import { MusicArtist, MusicGenre, MusicPlaylist, RadioStation, FavoriteLibrary, PersonalPage, PersonalSnapshot, PlaylistDetail, GlobalSearchResult } from '../model/PersonalLibrary';
import { safeRadioUrl } from '../utils/PersonalLibraryUtils';
import { NavidromeClient, SubsonicFailure } from './NavidromeClient';

export class PersonalLibraryStale extends Error {
  constructor() { super('音乐库已切换'); }
}

// Navidrome is the only media source. Every awaited response is checked against
// the account that issued it before data can reach a page.
export class PersonalLibrarySource {
  private state: () => PersonalSnapshot;
  private client: () => NavidromeClient;
  constructor(state: () => PersonalSnapshot, client: () => NavidromeClient) { this.state = state; this.client = client; }
  snapshot(): PersonalSnapshot { return this.state(); }
  refresh(): void { if (this.state().connected) { this.client().invalidateLibraryCache(); } }
  private check(key: string): void { if (this.state().accountKey !== key) { throw new PersonalLibraryStale(); } }
  private requireAccount(snapshot: PersonalSnapshot): void {
    if (!snapshot.connected) { throw new SubsonicFailure('请先在设置中连接 Navidrome'); }
  }

  async artists(): Promise<MusicArtist[]> {
    const snapshot = this.state();
    const items = snapshot.connected ? await this.client().artists() : [];
    this.check(snapshot.accountKey);
    return items.sort((a: MusicArtist, b: MusicArtist) => a.name.localeCompare(b.name));
  }

  async albums(query: string, offset: number = 0): Promise<PersonalPage<Album>> {
    const snapshot = this.state();
    const items = snapshot.connected ? (query.trim() ? await this.client().searchAlbums(query.trim(), offset) :
      await this.client().albums('alphabeticalByName', offset, 24)) : [];
    this.check(snapshot.accountKey);
    return { items, more: items.length === 24, offset: offset + items.length };
  }

  async artistAlbums(artist: MusicArtist): Promise<Album[]> {
    const snapshot = this.state();
    const client = this.client();
    this.requireAccount(snapshot);
    if (!artist.id.startsWith(client.accountPrefix('artist'))) { throw new PersonalLibraryStale(); }
    const items = await client.artistAlbums(artist.remoteId);
    this.check(snapshot.accountKey);
    return items;
  }

  async songs(query: string, offset: number = 0): Promise<PersonalPage<Track>> {
    const snapshot = this.state();
    const items = snapshot.connected ? await this.client().songs(query, offset) : [];
    this.check(snapshot.accountKey);
    return { items, more: items.length === 100, offset: offset + items.length };
  }

  async searchAll(query: string): Promise<GlobalSearchResult> {
    const snapshot = this.state();
    if (!snapshot.connected || !query.trim()) { return { songs: [], albums: [], artists: [] }; }
    const result = await this.client().searchAll(query);
    this.check(snapshot.accountKey);
    return result;
  }

  async genres(): Promise<MusicGenre[]> {
    const snapshot = this.state();
    const items = snapshot.connected ? await this.client().genres() : [];
    this.check(snapshot.accountKey);
    return items.sort((a: MusicGenre, b: MusicGenre) => a.name.localeCompare(b.name));
  }

  async genreSongs(genre: MusicGenre, offset: number = 0): Promise<PersonalPage<Track>> {
    const snapshot = this.state();
    const items = snapshot.connected ? await this.client().genreSongs(genre.name, offset) : [];
    this.check(snapshot.accountKey);
    return { items, more: items.length === 100, offset: offset + items.length };
  }

  async albumTracks(album: Album): Promise<Track[]> {
    const snapshot = this.state();
    this.requireAccount(snapshot);
    if (!album.id.startsWith(this.client().accountPrefix('album'))) { throw new PersonalLibraryStale(); }
    const tracks = await this.client().albumTracks(album.remoteId);
    this.check(snapshot.accountKey);
    return tracks;
  }

  async favorites(): Promise<FavoriteLibrary> {
    const snapshot = this.state();
    if (!snapshot.connected) {
      return { songs: [], albums: [], artists: [], warning: '连接 Navidrome 后可查看服务器收藏。' };
    }
    const client = this.client();
    try {
      const starred = await client.starred();
      this.check(snapshot.accountKey);
      return starred;
    } catch (error) {
      if (error instanceof PersonalLibraryStale) { throw error; }
      if (error instanceof SubsonicFailure && (error.code === 40 || error.code === 41)) { throw error; }
      return { songs: [], albums: [], artists: [], warning: '服务器收藏暂时未能加载，请稍后重试。' };
    }
  }

  async playlists(): Promise<MusicPlaylist[]> {
    const snapshot = this.state(); this.requireAccount(snapshot);
    const items = await this.client().playlists(); this.check(snapshot.accountKey); return items;
  }

  async playlist(playlist: MusicPlaylist): Promise<PlaylistDetail> {
    const snapshot = this.state(); this.requireAccount(snapshot);
    if (!playlist.id.startsWith(this.client().accountPrefix('playlist'))) { throw new PersonalLibraryStale(); }
    const items = await this.client().playlist(playlist.remoteId); this.check(snapshot.accountKey); return items;
  }

  async radios(): Promise<RadioStation[]> {
    const snapshot = this.state(); this.requireAccount(snapshot);
    const items = await this.client().radios(); this.check(snapshot.accountKey); return items;
  }

  radioTrack(station: RadioStation): Track {
    const snapshot = this.state(); this.requireAccount(snapshot);
    const url = safeRadioUrl(station.streamUrl);
    if (!url) { throw new SubsonicFailure('这个电台没有可用的 HTTP 或 HTTPS 播放地址'); }
    return { id: this.client().accountPrefix('radio') + station.id, title: station.name, artist: '电台直播', album: '在线电台',
      duration: 0, uri: url, cover: '' };
  }

  canEdit(playlist: MusicPlaylist): boolean {
    const snapshot = this.state();
    return snapshot.connected && !!playlist.owner && playlist.owner === snapshot.username && playlist.id.startsWith(this.client().accountPrefix('playlist'));
  }

  private remoteSongIds(tracks: Track[]): string[] {
    const prefix = this.client().accountTrackPrefix();
    if (tracks.some((track: Track) => !track.remoteId || !track.id.startsWith(prefix))) {
      throw new SubsonicFailure('播放列表只能添加当前 Navidrome 曲库中的歌曲');
    }
    const ids: string[] = [];
    tracks.forEach((track: Track) => { if (track.remoteId && !ids.includes(track.remoteId)) { ids.push(track.remoteId); } });
    return ids;
  }

  async createPlaylist(name: string, tracks: Track[]): Promise<MusicPlaylist> {
    const snapshot = this.state(); this.requireAccount(snapshot);
    const item = await this.client().createPlaylist(name, this.remoteSongIds(tracks));
    this.check(snapshot.accountKey); return item;
  }
  async addSongs(playlist: MusicPlaylist, tracks: Track[]): Promise<void> {
    const snapshot = this.state(); this.requireAccount(snapshot);
    if (!this.canEdit(playlist)) { throw new SubsonicFailure('只能修改自己创建的播放列表'); }
    await this.client().addPlaylistSongs(playlist.remoteId, this.remoteSongIds(tracks)); this.check(snapshot.accountKey);
  }
  async removeSongs(playlist: MusicPlaylist, songIndices: number[]): Promise<void> {
    const snapshot = this.state(); this.requireAccount(snapshot);
    if (!this.canEdit(playlist)) { throw new SubsonicFailure('只能修改自己创建的播放列表'); }
    await this.client().removePlaylistSongs(playlist.remoteId, songIndices); this.check(snapshot.accountKey);
  }
  async renamePlaylist(playlist: MusicPlaylist, name: string): Promise<void> {
    const snapshot = this.state(); this.requireAccount(snapshot);
    if (!this.canEdit(playlist)) { throw new SubsonicFailure('只能修改自己创建的播放列表'); }
    await this.client().renamePlaylist(playlist.remoteId, name); this.check(snapshot.accountKey);
  }
  async deletePlaylist(playlist: MusicPlaylist): Promise<void> {
    const snapshot = this.state(); this.requireAccount(snapshot);
    if (!this.canEdit(playlist)) { throw new SubsonicFailure('只能修改自己创建的播放列表'); }
    await this.client().deletePlaylist(playlist.remoteId); this.check(snapshot.accountKey);
  }
}
