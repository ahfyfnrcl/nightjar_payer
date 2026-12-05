import { hilog } from '@kit.PerformanceAnalysisKit';
import { Track } from '../model/Track';
import { LyricsDocument, LyricsOptions, ServerLyrics, StructuredLyrics, defaultLyricsOptions } from '../model/Lyrics';
import { parseLrc, parseStructuredTracks } from '../utils/LyricsUtils';

export interface LyricsAttempt {
  provider: string; status: string; httpCode: number; elapsedMs: number; candidates: number;
}
interface LyricCache { expiresAt: number; value: LyricsDocument | undefined; attempts: LyricsAttempt[]; }
interface LyricsServiceOptions { timeoutMs?: number; }

// Lyrics come from the connected Navidrome server only: structured lyrics when
// available, otherwise the legacy lyrics endpoint. No public or third-party
// lyric service is built in and no external address is ever requested.
// Diagnostics contain only provider/status/timing, never the song name, the
// server address or any authentication material.
export class LyricsService {
  onStatus: (message: string) => void = () => {};
  private epoch: number = 0;
  private cancellations: Set<() => void> = new Set();
  private cache: Map<string, LyricCache> = new Map();
  private attempts: LyricsAttempt[] = [];
  private options: LyricsOptions = defaultLyricsOptions();
  private timeoutMs: number;

  constructor(options: LyricsServiceOptions = {}) {
    this.timeoutMs = options.timeoutMs === undefined ? 8000 : options.timeoutMs;
  }

  cancel(): void {
    ++this.epoch;
    const callbacks = Array.from(this.cancellations); this.cancellations.clear();
    callbacks.forEach((cancel: () => void) => cancel());
  }
  clear(): void { this.cancel(); this.cache.clear(); }
  diagnostics(): LyricsAttempt[] { return this.attempts.map((entry: LyricsAttempt): LyricsAttempt => ({ provider: entry.provider, status: entry.status, httpCode: entry.httpCode, elapsedMs: entry.elapsedMs, candidates: entry.candidates })); }

  private trace(epoch: number, provider: string, status: string, code: number = 0, elapsed: number = 0, candidates: number = 0): void {
    if (epoch !== this.epoch) { return; }
    const entry: LyricsAttempt = { provider, status, httpCode: code, elapsedMs: elapsed, candidates };
    const at = this.attempts.findIndex((value: LyricsAttempt): boolean => value.provider === provider);
    if (at < 0) { this.attempts.push(entry); } else { this.attempts[at] = entry; }
    hilog.info(0, 'SimpleLyrics', 'provider=%{public}s status=%{public}s code=%{public}d elapsed=%{public}d candidates=%{public}d', provider, status, code, elapsed, candidates);
    if (status === 'requesting') { try { this.onStatus('正在从服务器查询歌词…'); } catch (_) {} }
  }

  message(): string {
    if (!this.options.serverEnabled) { return '歌词来源已关闭，可在设置中开启服务器歌词。'; }
    const messages = this.attempts.filter((entry: LyricsAttempt): boolean => entry.status !== 'found').map((entry: LyricsAttempt): string => {
      if (entry.status === 'timeout') { return '服务器歌词请求超时'; }
      if (entry.status === 'network') { return '服务器歌词网络连接失败'; }
      if (entry.status === 'server-error') { return '服务器歌词接口请求失败'; }
      if (entry.status === 'invalid') { return '服务器返回了无法识别的歌词'; }
      return '服务器没有提供这首歌词';
    });
    return messages.length ? messages.join('\n') : '暂无可用歌词，请重试。';
  }

  async load(track: Track, options: LyricsOptions, account: string,
    serverLoader: () => Promise<ServerLyrics>, force: boolean = false): Promise<LyricsDocument | undefined> {
    this.cancel();
    const epoch = this.epoch;
    this.attempts = []; this.options = { serverEnabled: options.serverEnabled };
    if (!track.remoteId || track.id.startsWith('radio:')) { return undefined; }
    const key = JSON.stringify([account, track.remoteId, track.title, track.artist, track.album, track.duration, options.serverEnabled]);
    const cached = this.cache.get(key);
    if (!force && cached && cached.expiresAt > Date.now()) { this.attempts = cached.attempts; return cached.value; }
    let document: LyricsDocument | undefined = undefined;
    if (options.serverEnabled) {
      const server = await this.server(serverLoader, epoch);
      if (epoch !== this.epoch) { return undefined; }
      if (server) {
        const structuredList = Array.isArray(server.structured) ? server.structured : [];
        document = parseStructuredTracks(structuredList, 'Navidrome');
        if (!document) { document = parseLrc(server.text, 'Navidrome'); }
        this.trace(epoch, 'Navidrome', document ? 'found' : 'not-found');
      }
    }
    if (epoch !== this.epoch) { return undefined; }
    if (document) { this.trace(epoch, document.provider, 'found', 200); }
    const transient = this.attempts.some((entry: LyricsAttempt): boolean =>
      ['timeout', 'network', 'server-error', 'invalid'].includes(entry.status));
    // A timeout or server error is not "lyrics missing". Do not keep it as a
    // negative result for a minute and make every later open search nothing.
    if (document || !transient) {
      if (this.cache.size >= 40) {
        const oldest = this.cache.keys().next().value as string | undefined;
        if (oldest !== undefined) { this.cache.delete(oldest); }
      }
      this.cache.set(key, { value: document, expiresAt: Date.now() + (document ? 30 * 60 * 1000 : 60000), attempts: this.diagnostics() });
    }
    return document;
  }

  private server(loader: () => Promise<ServerLyrics>, epoch: number): Promise<ServerLyrics | undefined> {
    const started = Date.now(); this.trace(epoch, 'Navidrome', 'requesting');
    return new Promise((resolve) => {
      let done = false; let timer = -1;
      const finish = (result: ServerLyrics | undefined, status: string): void => {
        if (done) { return; } done = true;
        if (timer >= 0) { clearTimeout(timer); }
        this.cancellations.delete(cancel);
        if (epoch === this.epoch && status) { this.trace(epoch, 'Navidrome', status, 0, Date.now() - started); }
        resolve(epoch === this.epoch ? result : undefined);
      };
      const cancel = (): void => finish(undefined, '');
      this.cancellations.add(cancel);
      timer = setTimeout(() => finish(undefined, 'timeout'), Math.min(5000, this.timeoutMs));
      try { loader().then((result: ServerLyrics) => finish(result, 'received')).catch(() => finish(undefined, 'server-error')); }
      catch (_) { finish(undefined, 'server-error'); }
    });
  }
}
