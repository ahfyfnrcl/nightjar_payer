import { media } from '@kit.MediaKit';
import { audio } from '@kit.AudioKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Track } from '../model/Track';
import { BackgroundPlaybackError } from './PlaybackError';
import { bufferEndpoint, bufferedAhead, measuredAhead } from '../utils/BufferedProgress';

// AVPlayer sizes its in-memory pre-download buffer as
// preferredBufferDuration * 1MB (docs: max 20MB, default 20MB). The official
// guidance for stalling playback is to ask for the maximum so the player keeps
// reading ahead instead of waiting for its 480KB download-start water line.
const PLAYER_BUFFER_SECONDS = 20;

// Loaded time ranges are the authoritative buffer source (API 26). While they
// keep arriving they outrank the CACHED_DURATION estimate, which is only a
// remaining-playable guess.
const RANGES_FRESH_MS = 5000;
const RANGES_REFRESH_MS = 1000;

export interface PlaybackState {
  playing: boolean;
  position: number;
  duration: number;
  loading: boolean;
  completed?: boolean;
  // Remaining playable audio ahead of `position`, in ms. undefined = unknown,
  // 0 = a valid empty buffer. Comes from the loaded time ranges when available,
  // otherwise from the AVPlayer CACHED_DURATION estimate.
  bufferedAhead?: number;
  // True only while AVPlayer reports BUFFERING_START and the user still wants
  // playback. Kept separate from `loading`, which also covers initial prepare.
  buffering?: boolean;
  // BUFFERING_PERCENT progress (0..100) while a stall is being refilled.
  bufferingPercent?: number;
}

export class MusicPlayer {
  onChange: (state: PlaybackState) => void = () => {};
  // Buffer-only notifications never change playback intent or background tasks.
  onBufferChange: (state: PlaybackState) => void = () => {};
  onCompleted: () => void = () => {};
  onError: (message: string) => void = () => {};
  beforePlay: () => Promise<void> = async () => {};
  canPlay: () => boolean = () => true;
  private player: media.AVPlayer | undefined = undefined;
  private generation: number = 0;
  private position: number = 0;
  private duration: number = 0;
  private operation: Promise<void> = Promise.resolve();
  private shouldPlay: boolean = true;
  private buffering: boolean = false;
  // Absolute playback endpoint (ms) covered by the last CACHED_DURATION report.
  // The SDK value is a remaining duration, so the endpoint is what lets the
  // display decrease as the real position advances.
  private bufferEnd: number | undefined = undefined;
  private reportedBufferDuration: number = 0;
  private activeSeekTarget: number | undefined = undefined;
  private queuedSeekTarget: number | undefined = undefined;
  // Loaded-range tracking. `rangesAt` is the last time the native player
  // reported real loaded ranges, so a stale report cannot outrank a fresh one.
  private rangesSupported: boolean = true;
  private rangesRequest: number = 0;
  private lastRangesRequestAt: number = 0;
  private rangesAt: number = 0;
  private bufferFromRanges: boolean = false;
  private bufferingPercent: number | undefined = undefined;
  private bufferPublishTimer: number = -1;
  private lastBufferPublishedAt: number = 0;
  private lastBufferKey: string = '';
  private lastNativeBufferAt: number = 0;
  private bufferReportVersion: number = 0;
  private bufferInfoRequest: number = 0;
  private bufferInfoPending: boolean = false;
  private lastBufferInfoAt: number = 0;
  private seekPending: boolean = false;
  private seekStartedAt: number = 0;
  private bufferingSince: number = 0;
  private lastBufferLogAt: number = 0;
  // Fallback when a platform seek never emits seekDone: accept buffer reports
  // again after this guard instead of hiding the layer forever.
  seekGuardMs: number = 1500;
  // After seekDone, ignore stragglers from before the seek for a short window.
  seekSettleMs: number = 250;
  private bufferAcceptAfter: number = 0;

  invalidate(): void {
    ++this.generation;
    this.shouldPlay = false;
    this.resetBufferTracking();
  }

  play(track: Track, position: number = 0): Promise<void> {
    this.shouldPlay = true;
    return this.load(track, Number.isFinite(position) ? Math.max(0, position) : 0);
  }

  // 只选中不播放时不需要实例化 AVPlayer；恢复播放时再走完整的加载流程。
  hasPlayer(): boolean { return !!this.player; }

  private load(track: Track, resumePosition: number = 0): Promise<void> {
    const generation = ++this.generation;
    this.operation = this.operation.then(async () => {
      if (generation !== this.generation) { return; }
      await this.releaseCurrent();
      if (generation !== this.generation) { return; }
      this.position = resumePosition;
      this.duration = track.duration;
      this.resetBufferTracking();
      this.emit(false, true);
      const player = await media.createAVPlayer();
      if (generation !== this.generation) { await player.release(); return; }
      this.player = player;
      player.on('stateChange', async (state: string) => {
        if (generation !== this.generation) { return; }
        try {
          if (state === 'initialized') {
            player.audioRendererInfo = { usage: audio.StreamUsage.STREAM_USAGE_MUSIC, rendererFlags: 0 };
            await this.applyPlaybackStrategy(player, generation);
            await player.prepare();
          } else if (state === 'prepared') {
            this.duration = player.duration;
            if (resumePosition > 0 && this.duration > 0) {
              this.beginSeek(player, Math.min(resumePosition, this.duration));
            }
            await this.startPlayback(player, generation);
          } else if (state === 'playing') {
            if (!this.shouldPlay || !this.canPlay()) { await player.pause(); return; }
            this.emit(true, false);
          } else if (state === 'paused') {
            // AVPlayer reports paused both for a user pause and while it waits
            // for network data. Keep showing the loading spinner in the latter
            // case instead of flashing the play glyph.
            if (this.buffering && this.shouldPlay && this.canPlay()) { this.emit(true, true); }
            else { this.emit(false, false); }
          } else if (state === 'completed') {
            this.resetBufferTracking();
            this.emit(false, false, true);
            this.onCompleted();
          }
        } catch (error) {
          if (generation === this.generation) {
            hilog.warn(0, 'SimplePlayback', 'Audio state transition failed state=%{public}s code=%{public}d', state, (error as BusinessError).code || 0);
            this.emit(false, false);
            this.onError('无法播放该音频，请检查服务器连接或音频格式');
          }
        }
      });
      player.on('timeUpdate', (position: number) => {
        if (generation !== this.generation) { return; }
        if (this.seekPending) {
          this.resolveSeekFromPosition(player);
          if (this.seekPending) { return; }
        }
        this.position = position;
        this.refreshLoadedRanges(player, generation);
        this.refreshBufferInfo(player, generation);
        // A queued timeUpdate may arrive after pause(). The player may not have
        // completed its state transition yet, so never report playing once the
        // user requested pause.
        if (!this.shouldPlay) { this.emit(false, false); return; }
        // While waiting for the network, a queued timeUpdate must not clear the
        // buffering spinner.
        if (this.buffering) { this.emit(true, true); return; }
        // Ignore updates while the player is still preparing: reporting
        // playing=false/loading=false there would flash the play glyph between the
        // loading spinner and the real playing state.
        if (player.state === 'playing') { this.emit(true, false); }
        else if (player.state === 'paused') { this.emit(false, false); }
      });
      player.on('error', (error: BusinessError) => {
        if (generation !== this.generation) { return; }
        this.resetBufferTracking();
        hilog.warn(0, 'SimplePlayback', 'Audio source error code=%{public}d', error.code || 0);
        this.emit(false, false);
        this.onError('音频加载失败，请检查服务器连接和网络');
      });
      player.on('audioInterrupt', (event: audio.InterruptEvent) => {
        if (generation !== this.generation) { return; }
        if (event.hintType === audio.InterruptHint.INTERRUPT_HINT_PAUSE ||
          event.hintType === audio.InterruptHint.INTERRUPT_HINT_STOP) { this.pause(); }
      });
      player.on('bufferingUpdate', (infoType: media.BufferingInfoType, value: number) => {
        if (generation !== this.generation) { return; }
        if (infoType === media.BufferingInfoType.BUFFERING_START) {
          // A stall while the user has paused is not a waiting-for-audio state
          // for the UI; leave it alone until playback is requested again.
          if (!this.shouldPlay) { return; }
          this.buffering = true;
          this.bufferingPercent = undefined;
          this.bufferingSince = Date.now();
          this.refreshBufferInfo(player, generation);
          hilog.info(0, 'SimplePlayback', 'buffer start gen=%{public}d pos=%{public}d ahead=%{public}s',
            generation, this.position, String(bufferedAhead(this.bufferEnd, this.position, this.duration)));
          // The start-of-track loading state is already published by load().
          // Only re-publish here for a stall during real playback.
          if (this.canPlay() && player.state === 'playing') { this.emit(true, true); }
          else { this.publishBuffer(); }
        } else if (infoType === media.BufferingInfoType.BUFFERING_END) {
          const waited = this.bufferingSince > 0 ? Date.now() - this.bufferingSince : 0;
          this.buffering = false;
          this.bufferingPercent = undefined;
          this.bufferingSince = 0;
          hilog.info(0, 'SimplePlayback', 'buffer end gen=%{public}d pos=%{public}d ahead=%{public}s waited=%{public}dms',
            generation, this.position, String(bufferedAhead(this.bufferEnd, this.position, this.duration)), waited);
          if (this.shouldPlay && this.canPlay() && player.state === 'playing') { this.emit(true, false); }
          else { this.publishBuffer(); }
        } else if (infoType === media.BufferingInfoType.CACHED_DURATION) {
          this.onCachedDuration(player, generation, value);
        } else if (infoType === media.BufferingInfoType.BUFFERING_PERCENT) {
          // Documented as the stall refill percentage, never a download fraction
          // of the whole song; only shown while a real stall is being refilled.
          if (!this.buffering || !this.shouldPlay || !Number.isFinite(value)) { return; }
          this.bufferingPercent = Math.max(0, Math.min(100, value));
          this.publishBuffer();
        }
      });
      player.on('seekDone', (position: number) => {
        if (generation !== this.generation) { return; }
        this.completeSeek(player, position);
      });
      player.url = track.uri;
    }).catch(() => {
      if (generation === this.generation) {
        this.emit(false, false);
        this.onError('播放器初始化失败');
      }
    });
    return this.operation;
  }

  async toggle(): Promise<void> {
    if (this.player?.state === 'playing') { await this.pause(); } else { await this.resume(); }
  }

  async pause(): Promise<void> {
    this.shouldPlay = false;
    this.buffering = false;
    this.bufferingSince = 0;
    // Keep bufferEnd: pausing does not invalidate already playable audio.
    try {
      if (this.player?.state === 'playing') { await this.player.pause(); }
      else { this.emit(false, false); }
    } catch (_) { this.onError('暂时无法暂停播放'); }
  }

  async resume(): Promise<void> {
    this.shouldPlay = true;
    try {
      if (this.player && ['paused', 'prepared', 'completed'].includes(this.player.state)) {
        await this.startPlayback(this.player, this.generation);
      }
    } catch (_) { this.onError('暂时无法恢复播放'); }
  }

  seek(position: number): void {
    const player = this.player;
    if (!Number.isFinite(position) || !player ||
      !['playing', 'paused', 'prepared', 'completed'].includes(player.state)) { return; }
    const target = Math.max(0, this.duration > 0 ? Math.min(this.duration, position) : position);
    // 位置先跟到目标：seekDone 之前的快照若是旧值，界面会把进度条弹回去再跳一次。
    // 期间到达的 timeUpdate 由 seekPending 分支拦住，不会把它回滚。
    this.position = target;
    this.invalidateBufferInfo();
    this.bufferEnd = undefined;
    this.reportedBufferDuration = 0;
    this.buffering = false;
    this.bufferingPercent = undefined;
    this.bufferingSince = 0;
    // The old ranges describe the previous position and must not suppress the
    // first post-seek reports.
    this.rangesAt = 0;
    this.bufferFromRanges = false;
    ++this.rangesRequest;
    // Native seekDone has no operation id. Serialize seeks and coalesce the
    // queued target, rather than letting an old completion unlock a newer seek.
    if (this.seekPending) { this.queuedSeekTarget = target; }
    else { this.beginSeek(player, target); }
    this.emit(this.shouldPlay && this.canPlay() && player.state === 'playing', false);
  }

  private beginSeek(player: media.AVPlayer, target: number): void {
    this.invalidateBufferInfo();
    this.bufferEnd = undefined;
    this.reportedBufferDuration = 0;
    this.rangesAt = 0;
    this.bufferFromRanges = false;
    ++this.rangesRequest;
    this.seekPending = true;
    this.activeSeekTarget = target;
    this.seekStartedAt = Date.now();
    this.bufferAcceptAfter = 0;
    try { player.seek(target, media.SeekMode.SEEK_CLOSEST); }
    catch (_) {
      this.seekPending = false;
      this.activeSeekTarget = undefined;
      this.queuedSeekTarget = undefined;
      this.onError('暂时无法跳转播放位置');
    }
  }

  private completeSeek(player: media.AVPlayer, position: number): void {
    if (!this.seekPending || this.activeSeekTarget === undefined || !Number.isFinite(position) || position < 0) { return; }
    // Ignore duplicate/late seekDone from a previous target. SEEK_CLOSEST may
    // land near, not exactly on, the requested audio frame.
    if (Math.abs(position - this.activeSeekTarget) > 2000) { return; }
    const queued = this.queuedSeekTarget;
    this.queuedSeekTarget = undefined;
    this.activeSeekTarget = undefined;
    this.seekPending = false;
    if (queued !== undefined) { this.beginSeek(player, queued); return; }
    this.position = position;
    this.bufferEnd = undefined;
    this.bufferAcceptAfter = Date.now() + this.seekSettleMs;
    // seekDone does not mean buffering ended; keep an outstanding stall flag.
    if (player.state === 'playing' || player.state === 'paused' || player.state === 'completed') {
      this.emit(this.shouldPlay && this.canPlay() && (player.state === 'playing' || this.buffering), this.buffering);
    }
  }

  private resolveSeekFromPosition(player: media.AVPlayer): void {
    if (!this.seekPending || this.activeSeekTarget === undefined || Date.now() - this.seekStartedAt < this.seekGuardMs) { return; }
    const position = this.currentPosition(player);
    // A timeout alone never makes old data fresh. Only recover without
    // seekDone when the actual player position confirms the active target.
    if (Math.abs(position - this.activeSeekTarget) <= 1500) { this.completeSeek(player, position); }
  }

  async release(): Promise<void> {
    ++this.generation;
    this.shouldPlay = false;
    this.resetBufferTracking();
    await this.operation;
    await this.releaseCurrent();
  }

  private async startPlayback(player: media.AVPlayer, generation: number): Promise<void> {
    if (generation !== this.generation) { return; }
    if (!this.shouldPlay || !this.canPlay()) { this.emit(false, false); return; }
    try { await this.beforePlay(); }
    catch (error) {
      if (generation === this.generation) {
        this.emit(false, false);
        this.onError(error instanceof BackgroundPlaybackError ? error.message : '后台播放服务未能启动，请检查媒体通知设置后重试');
      }
      return;
    }
    if (generation !== this.generation) { return; }
    if (!this.shouldPlay || !this.canPlay()) { this.emit(false, false); return; }
    await player.play();
  }

  private async releaseCurrent(): Promise<void> {
    if (this.player) {
      const player = this.player;
      this.player = undefined;
      try { await player.release(); } catch (_) {}
    }
  }

  // The player keeps its pre-download buffer at the requested size. This is a
  // best-effort setting: an older or stricter device may reject it, which must
  // never block preparation.
  private async applyPlaybackStrategy(player: media.AVPlayer, generation: number): Promise<void> {
    try {
      await player.setPlaybackStrategy({ preferredBufferDuration: PLAYER_BUFFER_SECONDS });
      hilog.info(0, 'SimplePlayback', 'buffer strategy gen=%{public}d seconds=%{public}d', generation, PLAYER_BUFFER_SECONDS);
    } catch (error) {
      hilog.warn(0, 'SimplePlayback', 'Playback strategy rejected code=%{public}d', (error as BusinessError).code || 0);
    }
  }

  private resetBufferTracking(): void {
    this.invalidateBufferInfo();
    this.cancelBufferPublish();
    this.lastBufferKey = '';
    this.lastBufferPublishedAt = 0;
    this.reportedBufferDuration = 0;
    this.rangesAt = 0;
    this.lastRangesRequestAt = 0;
    ++this.rangesRequest;
    this.bufferFromRanges = false;
    this.bufferingPercent = undefined;
    this.activeSeekTarget = undefined;
    this.queuedSeekTarget = undefined;
    this.bufferEnd = undefined;
    this.seekPending = false;
    this.seekStartedAt = 0;
    this.bufferAcceptAfter = 0;
    this.buffering = false;
    this.bufferingSince = 0;
  }

  private currentPosition(player: media.AVPlayer): number {
    const value = player.currentTime;
    return Number.isFinite(value) && value >= 0 ? value : this.position;
  }

  private onCachedDuration(player: media.AVPlayer, generation: number, value: number): void {
    if (this.seekPending) {
      this.resolveSeekFromPosition(player);
      if (this.seekPending) { return; }
    }
    if (Date.now() < this.bufferAcceptAfter) { return; }
    // Real loaded ranges are authoritative while they keep arriving; the
    // estimate only fills the gaps (older devices, or a stalled reporter).
    if (this.rangesFresh()) { return; }
    this.bufferFromRanges = false;
    const position = this.currentPosition(player);
    const end = bufferEndpoint(position, value, this.duration);
    this.bufferReportVersion++;
    if (end !== undefined) { this.lastNativeBufferAt = Date.now(); }
    this.bufferEnd = end;
    this.reportedBufferDuration = end === undefined ? 0 : value;
    this.publishBuffer();
    const now = Date.now();
    if (now - this.lastBufferLogAt >= 3000) {
      this.lastBufferLogAt = now;
      hilog.info(0, 'SimplePlayback', 'buffer cached gen=%{public}d pos=%{public}d cached=%{public}d known=%{public}s',
        generation, position, value, String(end !== undefined));
    }
  }

  private rangesFresh(): boolean {
    return this.rangesSupported && this.rangesAt > 0 && Date.now() - this.rangesAt < RANGES_FRESH_MS;
  }

  // API 26 exposes the real cached time ranges for network media. Using them
  // makes the progress bar agree with the label instead of extrapolating from
  // the CACHED_DURATION estimate, which can run out while audio still plays.
  private refreshLoadedRanges(player: media.AVPlayer, generation: number): void {
    if (!this.rangesSupported || this.seekPending || Date.now() < this.bufferAcceptAfter) { return; }
    if (!['prepared', 'playing', 'paused'].includes(player.state)) { return; }
    const now = Date.now();
    if (now - this.lastRangesRequestAt < RANGES_REFRESH_MS) { return; }
    if (typeof player.getLoadedTimeRanges !== 'function') { this.rangesSupported = false; return; }
    this.lastRangesRequestAt = now;
    const request = ++this.rangesRequest;
    const position = this.position;
    player.getLoadedTimeRanges().then((ranges: Array<media.Range>) => {
      if (generation !== this.generation || request !== this.rangesRequest || this.seekPending) { return; }
      const end = this.endpointFromRanges(ranges, position);
      if (end === undefined) { return; }
      this.rangesAt = Date.now();
      this.bufferFromRanges = true;
      this.bufferEnd = this.duration > 0 ? Math.min(end, this.duration) : end;
      this.reportedBufferDuration = Math.max(0, this.bufferEnd - position);
      this.publishBuffer();
    }).catch(() => { this.rangesSupported = false; });
  }

  // The endpoint is the furthest loaded range that still starts at or before
  // the current position; disjoint data ahead of a seek is not contiguous and
  // must not be reported as buffered. `undefined` keeps the estimate in charge.
  private endpointFromRanges(ranges: Array<media.Range>, position: number): number | undefined {
    if (!ranges || !ranges.length) { return undefined; }
    let endpoint: number | undefined = undefined;
    for (let i = 0; i < ranges.length; i++) {
      const range = ranges[i];
      const start = range.min;
      const end = range.max;
      if (!Number.isFinite(start) || !Number.isFinite(end) || start < 0 || end < start) { continue; }
      if (start > position) { continue; }
      endpoint = endpoint === undefined ? end : Math.max(endpoint, end);
    }
    return endpoint;
  }

  private invalidateBufferInfo(): void {
    ++this.bufferInfoRequest;
    this.bufferInfoPending = false;
    this.lastBufferInfoAt = 0;
    this.lastNativeBufferAt = 0;
  }

  private refreshBufferInfo(player: media.AVPlayer, generation: number): void {
    // Some sources send CACHED_DURATION only during startup. Use the native
    // snapshot as a low-frequency fallback, not byte/duration extrapolation.
    // BUFFER_DURATION is in SECONDS, unlike the event's milliseconds.
    const now = Date.now();
    if (this.seekPending || this.bufferInfoPending || this.rangesFresh() ||
      now - this.lastBufferInfoAt < 2000 ||
      now - this.lastNativeBufferAt < 2000 || !['prepared', 'playing', 'paused'].includes(player.state)) { return; }
    const request = ++this.bufferInfoRequest;
    const report = this.bufferReportVersion;
    const position = this.currentPosition(player);
    this.bufferInfoPending = true;
    this.lastBufferInfoAt = now;
    player.getPlaybackInfo().then((info: media.PlaybackInfo) => {
      if (generation !== this.generation || request !== this.bufferInfoRequest || this.seekPending || report !== this.bufferReportVersion) { return; }
      const seconds = info[media.PlaybackInfoKey.BUFFER_DURATION] as number;
      if (typeof seconds !== 'number' || !Number.isFinite(seconds) || seconds < 0) { return; }
      // Unsupported delegates can return a default 0 even while playing from
      // a large decoder buffer. Do not replace "unknown" with that fake zero.
      if (seconds === 0 && !this.buffering) { return; }
      const end = bufferEndpoint(position, seconds * 1000, this.duration);
      if (end === undefined) { return; }
      this.bufferFromRanges = false;
      this.bufferEnd = end;
      this.reportedBufferDuration = seconds * 1000;
      this.publishBuffer();
      if (Date.now() - this.lastBufferLogAt >= 3000) {
        this.lastBufferLogAt = Date.now();
        hilog.info(0, 'SimplePlayback', 'buffer info gen=%{public}d pos=%{public}d aheadMs=%{public}d', generation, position, seconds * 1000);
      }
    }).catch(() => {}).finally(() => {
      if (request === this.bufferInfoRequest) { this.bufferInfoPending = false; }
    });
  }

  private remainingBuffer(): number | undefined {
    // Loaded ranges are a measurement: an endpoint behind the position is a
    // valid empty buffer (0), never "unknown".
    if (this.bufferFromRanges) { return measuredAhead(this.bufferEnd, this.position, this.duration); }
    // An exhausted old positive estimate is UNKNOWN, not a new native zero.
    // Data can still be streaming even if this source stopped reporting it.
    if (this.bufferEnd !== undefined && this.reportedBufferDuration > 0 && this.position >= this.bufferEnd &&
      (this.duration <= 0 || this.position < this.duration)) { return undefined; }
    return bufferedAhead(this.bufferEnd, this.position, this.duration);
  }

  private state(playing: boolean, loading: boolean, completed: boolean = false): PlaybackState {
    const stalled = this.buffering && this.shouldPlay && !completed;
    return {
      playing, position: this.position, duration: this.duration, loading: loading || stalled, completed,
      bufferedAhead: this.remainingBuffer(), buffering: stalled,
      bufferingPercent: stalled ? this.bufferingPercent : undefined
    };
  }

  private bufferKey(state: PlaybackState): string {
    const percent = state.bufferingPercent === undefined ? '' : String(Math.round(state.bufferingPercent / 5));
    return (state.bufferedAhead === undefined ? 'unknown' : String(Math.round(state.bufferedAhead / 250))) +
      ':' + String(state.buffering) + ':' + percent;
  }

  private cancelBufferPublish(): void {
    if (this.bufferPublishTimer >= 0) { clearTimeout(this.bufferPublishTimer); this.bufferPublishTimer = -1; }
  }

  private publishBuffer(): void {
    const state = this.state(this.shouldPlay && this.canPlay() && this.player?.state === 'playing', false);
    if (this.bufferKey(state) === this.lastBufferKey) { return; }
    const wait = 200 - (Date.now() - this.lastBufferPublishedAt);
    if (wait > 0) {
      if (this.bufferPublishTimer < 0) {
        const generation = this.generation;
        this.bufferPublishTimer = setTimeout(() => {
          this.bufferPublishTimer = -1;
          if (generation === this.generation) { this.publishBuffer(); }
        }, wait);
      }
      return;
    }
    this.lastBufferKey = this.bufferKey(state);
    this.lastBufferPublishedAt = Date.now();
    this.onBufferChange(state);
  }

  private emit(playing: boolean, loading: boolean, completed: boolean = false): void {
    this.cancelBufferPublish();
    const state = this.state(playing, loading, completed);
    this.lastBufferKey = this.bufferKey(state);
    this.lastBufferPublishedAt = Date.now();
    this.onChange(state);
  }
}
