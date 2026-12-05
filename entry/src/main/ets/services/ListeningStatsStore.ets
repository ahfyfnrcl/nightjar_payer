import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Track } from '../model/Track';
import { PlayEvent, ListeningSnapshot } from '../utils/ListeningStats';

// Local-only listening history. Subsonic exposes no play history, so the card
// aggregates what this device actually observed. Events live in a JSON file
// (Preferences values are far too small for a month of plays) and are capped to
// keep the file bounded even for heavy listeners.

const KEEP_DAYS = 60;
const MAX_PLAYS = 4000;
const MAX_FAVORITES = 2000;
const DAY_MS = 24 * 60 * 60 * 1000;
const OPEN_PLAY_MS = 60 * 60 * 1000;
const SAVE_DELAY_MS = 4000;
const PUBLISH_GAP_MS = 15000;
// AppStorage key watched by the stats card; pages re-render when it changes.
export const LISTENING_STATS_REVISION_KEY = 'listeningStatsRevision';

export class ListeningStatsStore {
  private data: ListeningSnapshot = { plays: [], favorites: [] };
  private path: string = '';
  private saveTimer: number = -1;
  private openIndex: number = -1;
  private openAt: number = 0;
  private revision: number = 0;
  private publishedAt: number = 0;
  private lastDayKey: string = '';

  configure(context: common.UIAbilityContext): void {
    if (this.path) { return; }
    this.path = context.filesDir + '/listening_stats.json';
    this.load();
  }

  snapshot(): ListeningSnapshot { return this.data; }

  recordPlay(track: Track, at: number = Date.now()): void {
    this.prune(at);
    const event: PlayEvent = { at, artist: track.artist, album: track.album, ms: 0 };
    this.data.plays.push(event);
    if (this.data.plays.length > MAX_PLAYS) { this.data.plays.splice(0, this.data.plays.length - MAX_PLAYS); }
    this.openIndex = this.data.plays.length - 1;
    this.openAt = at;
    this.publish(at, false);
    this.scheduleSave();
  }

  // The runtime publishes the position about once per second; adding the delta
  // keeps 时长 proportional to real listening instead of the track length.
  addListened(ms: number): void {
    if (this.openIndex < 0 || this.openIndex >= this.data.plays.length) { return; }
    if (Date.now() - this.openAt > OPEN_PLAY_MS) { this.openIndex = -1; return; }
    if (!Number.isFinite(ms) || ms <= 0) { return; }
    this.data.plays[this.openIndex].ms += ms;
    this.publish(Date.now(), true);
    this.scheduleSave();
  }

  recordFavorite(at: number = Date.now()): void {
    this.data.favorites.push(at);
    if (this.data.favorites.length > MAX_FAVORITES) {
      this.data.favorites.splice(0, this.data.favorites.length - MAX_FAVORITES);
    }
    this.publish(at, false);
    this.scheduleSave();
  }

  clear(): void {
    if (this.saveTimer >= 0) { clearTimeout(this.saveTimer); this.saveTimer = -1; }
    this.data = { plays: [], favorites: [] };
    this.openIndex = -1;
    this.openAt = 0;
    this.save();
    this.publish(Date.now(), false);
  }

  private load(): void {
    try {
      const parsed = JSON.parse(fs.readTextSync(this.path)) as ListeningSnapshot;
      const plays: PlayEvent[] = Array.isArray(parsed.plays) ? parsed.plays : [];
      const favorites: number[] = Array.isArray(parsed.favorites) ? parsed.favorites : [];
      const now = Date.now();
      this.data = { plays: this.freshPlays(plays, now), favorites: this.freshFavorites(favorites, now) };
    } catch (_) {
      // No file yet (first launch) or unreadable/corrupt JSON: start empty.
      this.data = { plays: [], favorites: [] };
    }
    this.publish(Date.now(), false);
  }

  private freshPlays(plays: PlayEvent[], now: number): PlayEvent[] {
    const cutoff = now - KEEP_DAYS * DAY_MS;
    const kept: PlayEvent[] = [];
    for (let i = 0; i < plays.length; i++) {
      const event = plays[i];
      if (!event || !Number.isFinite(event.at) || event.at < cutoff || event.at > now + DAY_MS) { continue; }
      kept.push({ at: event.at, artist: event.artist || '', album: event.album || '',
        ms: Number.isFinite(event.ms) ? Math.max(0, event.ms) : 0 });
    }
    return kept.slice(Math.max(0, kept.length - MAX_PLAYS));
  }

  private freshFavorites(favorites: number[], now: number): number[] {
    const cutoff = now - KEEP_DAYS * DAY_MS;
    const kept: number[] = [];
    for (let i = 0; i < favorites.length; i++) {
      const at = favorites[i];
      if (Number.isFinite(at) && at >= cutoff && at <= now + DAY_MS) { kept.push(at); }
    }
    return kept.slice(Math.max(0, kept.length - MAX_FAVORITES));
  }

  private prune(now: number): void {
    const cutoff = now - KEEP_DAYS * DAY_MS;
    if (this.data.plays.length && this.data.plays[0].at < cutoff) {
      this.data.plays = this.freshPlays(this.data.plays, now);
      this.openIndex = -1;
    }
    if (this.data.favorites.length && this.data.favorites[0] < cutoff) {
      this.data.favorites = this.freshFavorites(this.data.favorites, now);
    }
  }

  refreshIfDayChanged(now: number = Date.now()): void {
    const key = this.dayKey(now);
    if (!this.lastDayKey) {
      this.lastDayKey = key;
      return;
    }
    if (this.lastDayKey !== key) {
      this.publish(now, false);
    }
  }

  private dayKey(at: number): string {
    const date = new Date(at);
    return `${date.getFullYear()}-${date.getMonth()}-${date.getDate()}`;
  }

  private publish(at: number, quiet: boolean): void {
    // Listening time changes every second; only push a UI refresh occasionally.
    if (quiet && at - this.publishedAt < PUBLISH_GAP_MS) { return; }
    this.publishedAt = at;
    this.lastDayKey = this.dayKey(at);
    this.revision++;
    AppStorage.setOrCreate(LISTENING_STATS_REVISION_KEY, this.revision);
  }

  private scheduleSave(): void {
    if (!this.path || this.saveTimer >= 0) { return; }
    this.saveTimer = setTimeout(() => { this.saveTimer = -1; this.save(); }, SAVE_DELAY_MS);
  }

  private save(): void {
    if (!this.path) { return; }
    try {
      const file = fs.openSync(this.path, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      try { fs.writeSync(file.fd, JSON.stringify(this.data)); }
      finally { fs.closeSync(file); }
    } catch (error) {
      hilog.warn(0, 'ListeningStats', 'stats save failed: %{public}s', (error as Error).message);
    }
  }
}

export const listeningStats = new ListeningStatsStore();
