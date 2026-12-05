import { Track } from '../model/Track';
import { Album } from '../model/Library';
import { FavoriteLibrary, MusicArtist } from '../model/PersonalLibrary';

export interface FavoritesBackend {
  starred(): Promise<FavoriteLibrary>;
  setSongStar(track: Track, starred: boolean): Promise<void>;
  setAlbumStar?(album: Album, starred: boolean): Promise<void>;
  setArtistStar?(artist: MusicArtist, starred: boolean): Promise<void>;
}

export interface FavoritesSnapshot {
  ids: string[];
  albumIds: string[];
  artistIds: string[];
  pending: string[];
  ready: boolean;
  loading: boolean;
}

// One source of truth for the player heart and loaded-song filters. Only the
// current server account is authoritative; old local favorites are not merged.
export class ServerFavorites {
  private backend: FavoritesBackend | undefined = undefined;
  private epoch: number = 0;
  private revision: number = 0;
  private ids: Set<string> = new Set();
  private albumIds: Set<string> = new Set();
  private artistIds: Set<string> = new Set();
  private pending: Set<string> = new Set();
  private ready: boolean = false;
  private loading: boolean = false;
  private request: Promise<void> | undefined = undefined;
  private observers: Set<(state: FavoritesSnapshot) => void> = new Set();

  bind(backend: FavoritesBackend | undefined): void {
    ++this.epoch;
    this.backend = backend;
    this.ids.clear(); this.albumIds.clear(); this.artistIds.clear(); this.pending.clear();
    this.ready = false; this.loading = false; this.request = undefined;
    this.publish();
  }

  snapshot(): FavoritesSnapshot {
    return {
      ids: Array.from(this.ids), albumIds: Array.from(this.albumIds), artistIds: Array.from(this.artistIds),
      pending: Array.from(this.pending), ready: this.ready, loading: this.loading
    };
  }

  subscribe(observer: (state: FavoritesSnapshot) => void): () => void {
    this.observers.add(observer); try { observer(this.snapshot()); } catch (_) {}
    return () => { this.observers.delete(observer); };
  }

  refresh(): Promise<void> {
    if (this.request) { return this.request; }
    const backend = this.backend;
    if (!backend) { return Promise.resolve(); }
    const epoch = this.epoch;
    const revision = this.revision;
    this.loading = true; this.publish();
    const request = backend.starred().then((library: FavoriteLibrary) => {
      if (epoch !== this.epoch || revision !== this.revision || this.pending.size > 0) { return; }
      this.ids = new Set(library.songs.map((track: Track): string => track.id));
      this.albumIds = new Set(library.albums.map((album: Album): string => album.id));
      this.artistIds = new Set(library.artists.map((artist: MusicArtist): string => artist.id));
      this.ready = true;
    }).finally(() => {
      if (epoch === this.epoch && this.request === request) {
        this.request = undefined; this.loading = false; this.publish();
      }
    });
    this.request = request;
    return request;
  }

  private async toggleEntity(id: string, set: Set<string>,
    applyRemote: (starred: boolean) => Promise<void>): Promise<boolean> {
    const backend = this.backend;
    const epoch = this.epoch;
    if (!backend) { throw new Error('请先连接 Navidrome'); }
    if (!this.ready) {
      try { await this.refresh(); } catch (error) { if (epoch !== this.epoch) { return false; } throw error as Error; }
    }
    if (epoch !== this.epoch || !this.ready || this.pending.has(id)) { return false; }
    const previous = set.has(id);
    this.pending.add(id); ++this.revision;
    if (previous) { set.delete(id); } else { set.add(id); }
    this.publish();
    try {
      await applyRemote(!previous);
      return epoch === this.epoch;
    } catch (error) {
      if (epoch !== this.epoch) { return false; }
      if (previous) { set.add(id); } else { set.delete(id); }
      throw error as Error;
    } finally {
      if (epoch === this.epoch) { ++this.revision; this.pending.delete(id); this.publish(); }
    }
  }

  async toggle(track: Track): Promise<boolean> {
    return this.toggleEntity(track.id, this.ids, (starred: boolean) => {
      if (!this.backend) { return Promise.reject(new Error('请先连接 Navidrome')); }
      return this.backend.setSongStar(track, starred);
    });
  }

  async toggleAlbum(album: Album): Promise<boolean> {
    return this.toggleEntity(album.id, this.albumIds, (starred: boolean) => {
      if (!this.backend || !this.backend.setAlbumStar) { return Promise.reject(new Error('当前服务器不支持收藏专辑')); }
      return this.backend.setAlbumStar(album, starred);
    });
  }

  async toggleArtist(artist: MusicArtist): Promise<boolean> {
    return this.toggleEntity(artist.id, this.artistIds, (starred: boolean) => {
      if (!this.backend || !this.backend.setArtistStar) { return Promise.reject(new Error('当前服务器不支持收藏艺术家')); }
      return this.backend.setArtistStar(artist, starred);
    });
  }

  private publish(): void {
    this.observers.forEach((observer: (state: FavoritesSnapshot) => void) => { try { observer(this.snapshot()); } catch (_) {} });
  }
}
