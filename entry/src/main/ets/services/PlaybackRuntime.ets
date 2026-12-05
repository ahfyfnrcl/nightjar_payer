import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Track, SubsonicSong } from '../model/Track';
import { MusicPlayer, PlaybackState } from './MusicPlayer';
import { LibraryStore } from './LibraryStore';
import { BackgroundAudioSession } from './BackgroundAudioSession';
import { QueueTarget, buildQueueWindow, resolveQueueIndex, stepTarget, targetFor } from '../utils/PlaybackPaging';

// 随机模式只会在队列里挑歌；每播几首补一批服务器随机歌曲，队列因此能覆盖整个曲库。
const SHUFFLE_APPEND_EVERY = 3;
const SHUFFLE_QUEUE_LIMIT = 240;

export interface PlaybackSnapshot {
  current: Track | undefined;
  currentIndex: number;
  currentTarget: QueueTarget | undefined;
  previous: QueueTarget | undefined;
  next: QueueTarget | undefined;
  queue: Track[];
  mode: number;
  sequence: number;
  queueVersion: number;
  state: PlaybackState;
  error: string;
  errorVersion: number;
  sleepTimerMinutes: number;
  sleepTimerEndsAt: number;
  sleepAfterTrack: boolean;
}

// One runtime per Ability/process. UI subscribers can disappear and reconnect;
// the actual player, queue and automatic next-track callbacks never belong to a page.
export class PlaybackRuntime {
  private engine: MusicPlayer = new MusicPlayer();
  private support: BackgroundAudioSession;
  private observers: Set<(snapshot: PlaybackSnapshot) => void> = new Set();
  private current: Track | undefined = undefined;
  private currentIndex: number = -1;
  private currentTarget: QueueTarget | undefined = undefined;
  private previousTarget: QueueTarget | undefined = undefined;
  private nextTarget: QueueTarget | undefined = undefined;
  private targetSignature: string = '';
  // Bumped whenever current/queue/mode changes. Captured page targets carry
  // this value so a late gesture cannot commit a target from an older state.
  private generation: number = 0;
  private queue: Track[] = [];
  private mode: number = 0;
  private sequence: number = 0;
  private queueVersion: number = 0;
  private state: PlaybackState = { playing: false, loading: false, position: 0, duration: 0, bufferedAhead: undefined, buffering: false };
  private error: string = '';
  private errorVersion: number = 0;
  private wantsPlay: boolean = false;
  private foreground: boolean = true;
  private lastDiagnostic: number = 0;
  private startedAt: number = 0;
  private historySequence: number = -1;
  private scrobbleSequence: number = -1;
  private context: common.UIAbilityContext | undefined = undefined;
  private commands: Promise<void> = Promise.resolve();
  private sleepTimerHandle: number = -1;
  private sleepTimerMinutes: number = 0;
  private sleepTimerEndsAt: number = 0;
  private sleepAfterTrack: boolean = false;
  private settingsStore: LibraryStore | undefined = undefined;
  private settingsWrites: Promise<void> = Promise.resolve();
  private randomLoader: (() => Promise<Track[]>) | undefined = undefined;
  private trackResolver: ((track: Track) => Track) | undefined = undefined;
  private upNextIds: string[] = [];
  private appendingRandom: boolean = false;
  private startsSinceRandom: number = 0;

  constructor() {
    this.support = new BackgroundAudioSession({
      play: () => { this.resume().catch(() => this.fail('暂时无法恢复播放')); },
      pause: () => { this.pause().catch(() => this.fail('暂时无法暂停播放')); },
      toggle: () => { this.toggle().catch(() => this.fail('暂时无法切换播放状态')); },
      next: () => this.skip(1), previous: () => this.skip(-1),
      seek: (position: number) => this.seek(position), stop: () => { this.stop(); },
      cycleMode: () => this.setMode((this.mode + 1) % 3)
    });
    this.support.onCancelled = () => { this.pause(); };
    this.engine.canPlay = () => this.wantsPlay;
    this.engine.beforePlay = async () => { if (this.current && this.wantsPlay) { await this.support.begin(this.current); } };
    this.engine.onChange = (state: PlaybackState) => {
      if (state.completed && this.queue.length && this.wantsPlay) {
        this.state = { playing: false, loading: true, position: state.position, duration: state.duration,
          bufferedAhead: undefined, buffering: false };
      } else {
        this.state = state;
        this.support.update(this.current, state, this.mode);
      }
      if (state.playing && !state.loading && this.startedAt > 0) {
        hilog.info(0, 'SimplePlayback', 'start latency=%{public}dms', Date.now() - this.startedAt);
        this.startedAt = 0;
      }
      this.publish();
      if (!this.foreground && state.playing && Date.now() - this.lastDiagnostic >= 10000) {
        this.lastDiagnostic = Date.now();
        hilog.info(0, 'SimplePlayback', 'Background audio progressing, seq=%{public}d position=%{public}d', this.sequence, state.position);
      }
    };
    this.engine.onCompleted = () => {
      if (this.sleepAfterTrack) {
        this.sleepAfterTrack = false;
        this.wantsPlay = false;
        this.state = { playing: false, loading: false, position: this.state.position, duration: this.state.duration,
          bufferedAhead: undefined, buffering: false };
        this.support.update(this.current, this.state, this.mode, true);
        this.publish();
        return;
      }
      if (this.wantsPlay) { this.skip(1, true); }
      else {
        this.state = { playing: false, loading: false, position: this.state.position, duration: this.state.duration,
          bufferedAhead: undefined, buffering: false };
        this.support.update(this.current, this.state, this.mode);
        this.publish();
      }
    };
    this.engine.onError = (message: string) => this.fail(message);
    this.engine.onBufferChange = (state: PlaybackState) => {
      // These are display-only estimates: never synchronize AVSession or
      // record playback starts from them.
      this.state.bufferedAhead = state.bufferedAhead;
      this.state.buffering = state.buffering;
      this.state.bufferingPercent = state.bufferingPercent;
      this.notifyObservers();
    };
  }

  configure(context: common.UIAbilityContext): void {
    this.context = context;
    if (!this.settingsStore) {
      try {
        this.settingsStore = new LibraryStore(context);
        // 循环模式属于用户偏好：重启后沿用上次的选择，而不是回到列表循环。
        const saved = Number(this.settingsStore.read('play_mode', '0'));
        if (Number.isFinite(saved)) { this.mode = Math.max(0, Math.min(2, Math.trunc(saved))); }
      } catch (_) { hilog.warn(0, 'SimplePlayback', 'Playback mode preference unavailable'); }
    }
    this.commands = this.commands.catch(() => {}).then(() => this.support.configure(context));
  }

  subscribe(observer: (snapshot: PlaybackSnapshot) => void): () => void {
    this.observers.add(observer);
    try { observer(this.snapshot()); } catch (_) { hilog.warn(0, 'SimplePlayback', 'Playback observer failed'); }
    return () => { this.observers.delete(observer); };
  }

  snapshot(): PlaybackSnapshot {
    this.ensureTargets();
    return { current: this.current, currentIndex: this.currentIndex, currentTarget: this.currentTarget,
      previous: this.previousTarget, next: this.nextTarget,
      queue: this.queue.slice(), mode: this.mode, sequence: this.sequence,
      queueVersion: this.queueVersion, state: this.state, error: this.error, errorVersion: this.errorVersion,
      sleepTimerMinutes: this.sleepTimerMinutes, sleepTimerEndsAt: this.sleepTimerEndsAt,
      sleepAfterTrack: this.sleepAfterTrack };
  }

  private resolveUpNextIndex(): number {
    for (let i = 0; i < this.upNextIds.length; i++) {
      const id = this.upNextIds[i];
      const index = this.queue.findIndex((item: Track) => item.id === id);
      if (index >= 0 && index !== this.currentIndex) { return index; }
    }
    return -1;
  }

  // Recomputes the two neighbours only when the queue/mode/current changed. In
  // random mode this is the single source of truth for both the preview page
  // and the track that a swipe/next button commits.
  private ensureTargets(): void {
    const signature = this.generation + ':' + this.queueVersion + ':' + this.mode + ':' + this.currentIndex;
    if (signature === this.targetSignature) { return; }
    this.targetSignature = signature;
    const window = buildQueueWindow(this.queue, this.currentIndex, this.mode, this.queueVersion, this.generation);
    this.currentTarget = window.current;
    this.previousTarget = window.previous;
    this.nextTarget = window.next;
    if (this.mode === 2 && this.upNextIds.length && this.queue.length > 1) {
      const forcedIndex = this.resolveUpNextIndex();
      if (forcedIndex >= 0) {
        const forced = targetFor(this.queue, forcedIndex, this.queueVersion, this.generation);
        if (forced) {
          this.nextTarget = forced;
          if (this.previousTarget && this.previousTarget.index === forcedIndex && this.queue.length > 2) {
            this.previousTarget = stepTarget(this.queue, this.currentIndex, this.mode, -1, this.queueVersion, this.generation, Math.random, [forcedIndex]);
          }
        }
      }
    }
  }

  play(track: Track, tracks: Track[], index: number = -1): Promise<void> {
    this.engine.invalidate();
    this.startsSinceRandom = 0;
    this.upNextIds = [];
    this.adoptQueue(track, tracks, index);
    return this.startCurrent();
  }

  // 只选中歌曲并准备队列，不启动音频；用户按下播放时才真正开始加载。
  // “进应用先看到一首歌”和“是否出声”因此可以分开控制。
  cue(track: Track, tracks: Track[], index: number = -1): void {
    this.engine.invalidate();
    this.upNextIds = [];
    this.adoptQueue(track, tracks, index);
    this.wantsPlay = false;
    this.error = '';
    this.state = { playing: false, loading: false, position: 0, duration: track.duration,
      bufferedAhead: undefined, buffering: false };
    this.invalidateTargets();
    this.publish();
  }

  private adoptQueue(track: Track, tracks: Track[], index: number): void {
    this.queueVersion++;
    this.queue = tracks.length ? tracks.slice() : [track];
    const at = resolveQueueIndex(this.queue, track, index);
    if (at >= 0) {
      this.currentIndex = at;
      this.current = this.queue[at];
    } else {
      // Keep the requested song as the current entry even if the caller's list
      // does not contain it; otherwise the player would silently show the
      // first queued song instead.
      this.queue = [track].concat(this.queue);
      this.currentIndex = 0;
      this.current = track;
    }
  }

  private invalidateTargets(): void {
    ++this.generation;
    this.targetSignature = '';
  }

  // Commits a page target chosen by the pager. Targets from an older queue are
  // rejected, and the entry that is already active is never restarted, so a
  // programmatic re-centre or a duplicate callback cannot re-trigger playback.
  commit(target: QueueTarget | undefined): boolean {
    // A target captured before an external skip/mode/queue/account change is
    // stale even when the queue itself (queueVersion) did not change.
    if (!target || target.generation !== this.generation) { return false; }
    if (target.queueVersion !== this.queueVersion) { return false; }
    if (target.index < 0 || target.index >= this.queue.length) { return false; }
    if (this.queue[target.index].id !== target.track.id) { return false; }
    if (target.index === this.currentIndex && this.current?.id === target.track.id) { return false; }
    this.startIndex(target.index);
    return true;
  }

  // Extends the queue without touching playback. The queue sheet's "load more"
  // pages through the server library exactly like the songs list does.
  appendToQueue(tracks: Track[]): void {
    if (!tracks.length || !this.queue.length) { return; }
    const known = new Set<string>(this.queue.map((track: Track) => track.id));
    const added = tracks.filter((track: Track) => !known.has(track.id));
    if (!added.length) { return; }
    this.queue = this.queue.concat(added);
    this.queueVersion++;
    this.invalidateTargets();
    this.support.update(this.current, this.state, this.mode);
    this.publish();
  }

  playNext(track: Track): boolean {
    if (!this.queue.length || this.currentIndex < 0) {
      this.play(track, [track], 0).catch(() => {});
      return true;
    }
    const nextQueue = this.queue.slice();
    const existing = nextQueue.findIndex((item: Track) => item.id === track.id);
    if (existing === this.currentIndex) { return false; }
    if (existing >= 0) {
      nextQueue.splice(existing, 1);
      if (existing < this.currentIndex) { this.currentIndex--; }
    }
    nextQueue.splice(this.currentIndex + 1, 0, track);
    this.queue = nextQueue;
    this.upNextIds = [track.id].concat(this.upNextIds.filter((id: string) => id !== track.id));
    this.queueVersion++;
    this.invalidateTargets();
    this.support.update(this.current, this.state, this.mode);
    this.publish();
    return true;
  }

  enqueue(track: Track): boolean {
    if (!this.queue.length || this.currentIndex < 0) {
      this.play(track, [track], 0).catch(() => {});
      return true;
    }
    const before = this.queue.length;
    this.appendToQueue([track]);
    return this.queue.length > before;
  }

  removeFromQueue(index: number): void {
    if (index < 0 || index >= this.queue.length) { return; }
    if (this.queue.length === 1) {
      this.stop().catch(() => {});
      return;
    }
    const removedId = this.queue[index].id;
    const nextQueue = this.queue.slice();
    nextQueue.splice(index, 1);
    if (!nextQueue.some((item: Track) => item.id === removedId)) {
      this.upNextIds = this.upNextIds.filter((id: string) => id !== removedId);
    }
    if (index < this.currentIndex) {
      this.queue = nextQueue;
      this.currentIndex--;
      this.queueVersion++;
      this.invalidateTargets();
      this.support.update(this.current, this.state, this.mode);
      this.publish();
      return;
    }
    if (index === this.currentIndex) {
      const nextIndex = Math.min(index, nextQueue.length - 1);
      this.queue = nextQueue;
      this.currentIndex = nextIndex;
      this.current = nextQueue[nextIndex];
      this.queueVersion++;
      this.invalidateTargets();
      if (this.wantsPlay) { this.startCurrent().catch(() => {}); }
      else { this.cue(this.current, this.queue, this.currentIndex); }
      return;
    }
    this.queue = nextQueue;
    this.queueVersion++;
    this.invalidateTargets();
    this.support.update(this.current, this.state, this.mode);
    this.publish();
  }

  clearQueue(): Promise<void> {
    return this.stop();
  }

  playShuffled(tracks: Track[]): Promise<void> {
    if (!tracks.length) { return Promise.resolve(); }
    const shuffled = tracks.slice();
    for (let i = shuffled.length - 1; i > 0; i--) {
      const j = Math.floor(Math.random() * (i + 1));
      const temp = shuffled[i];
      shuffled[i] = shuffled[j];
      shuffled[j] = temp;
    }
    return this.play(shuffled[0], shuffled, 0);
  }

  private startIndex(index: number): void {
    if (index < 0 || index >= this.queue.length) { return; }
    this.currentIndex = index;
    this.current = this.queue[index];
    this.startCurrent().catch(() => {});
  }

  private startCurrent(position: number = 0): Promise<void> {
    const track = this.current;
    if (!track) { return Promise.resolve(); }
    const sequence = ++this.sequence;
    this.engine.invalidate();
    if (this.upNextIds.length) {
      this.upNextIds = this.upNextIds.filter((id: string) => id !== track.id);
    }
    this.invalidateTargets();
    this.startedAt = Date.now();
    this.error = '';
    this.wantsPlay = true;
    this.state = { playing: false, loading: true, position: position, duration: track.duration,
      bufferedAhead: undefined, buffering: false };
    this.publish();
    this.extendShuffleQueue();
    this.commands = this.commands.catch(() => {}).then(async () => {
      if (sequence !== this.sequence) { return; }
      try {
        // Request before starting a remote load, so an immediate Home action is protected too.
        await this.support.begin(track);
        if (sequence !== this.sequence) { return; }
        const playable = this.trackResolver ? this.trackResolver(track) : track;
        await this.engine.play(playable, position);
      } catch (error) {
        if (sequence === this.sequence) { this.fail((error as Error).message || '后台播放启动失败'); }
      }
    });
    return this.commands;
  }

  async toggle(): Promise<void> {
    if (this.state.playing || (this.state.loading && this.wantsPlay)) { await this.pause(); }
    else { await this.resume(); }
  }

  // Retry the exact queue position. Re-running play(current, queue) would use
  // the first id match and lose the position when the queue repeats a song.
  private replayCurrent(): Promise<void> {
    if (!this.current) { return Promise.resolve(); }
    if (this.currentIndex >= 0 && this.currentIndex < this.queue.length) {
      this.startIndex(this.currentIndex);
      return this.commands;
    }
    return this.play(this.current, this.queue);
  }

  resume(): Promise<void> {
    if (!this.current || this.state.playing || (this.state.loading && this.wantsPlay)) { return Promise.resolve(); }
    if (this.error) { return this.replayCurrent(); }
    // cue() 只记录了选中项，尚未创建 AVPlayer；第一次播放从这里开始。
    if (!this.engine.hasPlayer()) { return this.startCurrent(); }
    this.wantsPlay = true;
    this.commands = this.commands.catch(() => {}).then(() => this.engine.resume());
    return this.commands;
  }

  pause(): Promise<void> {
    this.wantsPlay = false;
    const sequence = this.sequence;
    // Pause the actual decoder now, even when an earlier play/resume is waiting
    // for AVSession or a background-task operation. Never queue audible pause.
    const paused = this.engine.pause().then(() => {
      if (sequence !== this.sequence || this.wantsPlay) { return; }
      this.state = { playing: false, loading: false, position: this.state.position, duration: this.state.duration,
        bufferedAhead: this.state.bufferedAhead, buffering: false };
      this.support.update(this.current, this.state, this.mode, true);
      this.publish();
    });
    this.commands = this.commands.catch(() => {}).then(async () => {
      await paused;
      if (sequence !== this.sequence || this.wantsPlay) { return; }
      this.state = { playing: false, loading: false, position: this.state.position, duration: this.state.duration,
        bufferedAhead: this.state.bufferedAhead, buffering: false };
      this.support.update(this.current, this.state, this.mode, true);
      await this.support.flush();
      this.publish();
    });
    return this.commands;
  }

  skip(step: number, automatic: boolean = false): void {
    if (!this.queue.length) { return; }
    // Repeat one only applies to natural completion; manual steps and swipes
    // still move through the queue.
    if (automatic && this.mode === 1) {
      this.startIndex(this.currentIndex >= 0 ? this.currentIndex : 0);
      return;
    }
    this.ensureTargets();
    const target = step < 0 ? this.previousTarget : this.nextTarget;
    if (target) { this.commit(target); return; }
    // A one-song queue has no neighbour page to swipe to, but natural
    // completion in list-loop still repeats that song.
    if (automatic && this.queue.length === 1) {
      this.startIndex(this.currentIndex >= 0 ? this.currentIndex : 0);
    }
  }

  setMode(mode: number): void {
    const next = Math.max(0, Math.min(2, mode));
    // Selecting the already-active mode must not re-randomise the neighbours:
    // the pager would keep showing the old preview while the runtime computed a
    // different next track.
    if (next === this.mode) { return; }
    this.mode = next;
    this.invalidateTargets();
    this.support.update(this.current, this.state, this.mode);
    this.publish();
    const store = this.settingsStore;
    if (store) {
      this.settingsWrites = this.settingsWrites.catch(() => {})
        .then(() => store.write('play_mode', String(this.mode)));
      this.settingsWrites.catch(() => hilog.warn(0, 'SimplePlayback', 'Playback mode could not be saved'));
    }
    if (this.mode === 2) { this.extendShuffleQueue(true); }
  }

  // 由 UI 注入，负责去服务器取一批全库随机歌曲（失败返回空数组）。
  setRandomLoader(loader: (() => Promise<Track[]>) | undefined): void { this.randomLoader = loader; }

  // 由 UI 注入，在真正开始播放前按当前在线音质等配置重新解析流地址。
  setTrackResolver(resolver: ((track: Track) => Track) | undefined): void { this.trackResolver = resolver; }

  private extendShuffleQueue(force: boolean = false): void {
    if (this.mode !== 2 || !this.randomLoader || this.appendingRandom) { return; }
    this.startsSinceRandom++;
    if (!force && this.startsSinceRandom < SHUFFLE_APPEND_EVERY) { return; }
    if (this.queue.length >= SHUFFLE_QUEUE_LIMIT) { return; }
    this.startsSinceRandom = 0;
    this.appendingRandom = true;
    this.randomLoader().then((tracks: Track[]) => {
      this.appendingRandom = false;
      // 用户在请求期间切回其它模式时不要把随机结果塞进队列。
      if (this.mode === 2 && tracks.length) { this.appendToQueue(tracks); }
    }).catch(() => { this.appendingRandom = false; });
  }

  seek(position: number): void {
    this.engine.seek(position);
  }

  // Sleep timer lives in the Ability-level runtime so it still fires while the
  // page is gone and playback keeps running in the background.
  setSleepTimer(minutes: number): void {
    if (this.sleepTimerHandle >= 0) { clearTimeout(this.sleepTimerHandle); this.sleepTimerHandle = -1; }
    this.sleepAfterTrack = false;
    this.sleepTimerMinutes = Math.max(0, Math.floor(minutes));
    this.sleepTimerEndsAt = 0;
    if (this.sleepTimerMinutes > 0) {
      this.sleepTimerEndsAt = Date.now() + this.sleepTimerMinutes * 60000;
      const handle = setTimeout(() => {
        if (this.sleepTimerHandle !== handle) { return; }
        this.sleepTimerHandle = -1;
        this.sleepTimerMinutes = 0;
        this.sleepTimerEndsAt = 0;
        this.pause().catch(() => {});
        this.publish();
      }, this.sleepTimerMinutes * 60000);
      this.sleepTimerHandle = handle;
    }
    this.publish();
  }

  setSleepAfterTrack(enabled: boolean): void {
    if (enabled && this.sleepTimerHandle >= 0) {
      clearTimeout(this.sleepTimerHandle);
      this.sleepTimerHandle = -1;
      this.sleepTimerMinutes = 0;
      this.sleepTimerEndsAt = 0;
    }
    this.sleepAfterTrack = enabled;
    this.publish();
  }

  private clearSleepTimer(): void {
    if (this.sleepTimerHandle >= 0) { clearTimeout(this.sleepTimerHandle); }
    this.sleepTimerHandle = -1;
    this.sleepTimerMinutes = 0;
    this.sleepTimerEndsAt = 0;
    this.sleepAfterTrack = false;
  }

  stop(): Promise<void> {
    const sequence = ++this.sequence;
    this.engine.invalidate();
    this.clearSleepTimer();
    this.wantsPlay = false;
    this.current = undefined;
    this.currentIndex = -1;
    this.currentTarget = undefined;
    this.previousTarget = undefined;
    this.nextTarget = undefined;
    this.upNextIds = [];
    this.invalidateTargets();
    this.queue = [];
    this.queueVersion++;
    this.error = '';
    this.state = { playing: false, loading: false, position: 0, duration: 0, bufferedAhead: undefined, buffering: false };
    this.startedAt = 0;
    this.publish();
    this.commands = this.commands.catch(() => {}).then(async () => {
      try { await this.engine.release(); } catch (_) {}
      await this.support.stop();
      if (sequence === this.sequence) { this.publish(); }
    });
    return this.commands;
  }

  isForeground(): boolean { return this.foreground; }

  claimPlaybackStart(sequence: number): boolean {
    if (sequence !== this.sequence || sequence === this.historySequence || !this.state.playing) { return false; }
    this.historySequence = sequence;
    return true;
  }

  claimScrobble(sequence: number): boolean {
    if (sequence !== this.sequence || sequence === this.scrobbleSequence || !this.state.playing) { return false; }
    this.scrobbleSequence = sequence;
    return true;
  }

  setForeground(foreground: boolean): void {
    this.foreground = foreground;
    hilog.info(0, 'SimplePlayback', 'Ability foreground=%{public}s playing=%{public}s', String(foreground), String(this.state.playing));
  }

  async flush(): Promise<void> { await this.commands; await this.support.flush(); await this.settingsWrites; }

  async moveToBackground(): Promise<void> {
    await this.commands;
    if (!this.context) { return; }
    await this.context.moveAbilityToBackground();
  }

  shutdown(): Promise<void> {
    this.context = undefined;
    this.observers.clear();
    this.stop();
    this.commands = this.commands.catch(() => {}).then(async () => {
      await this.support.destroy();
      await this.settingsWrites.catch(() => {});
    });
    return this.commands;
  }

  private fail(message: string): void {
    this.error = message;
    this.errorVersion++;
    this.wantsPlay = false;
    this.state = { playing: false, loading: false, position: this.state.position, duration: this.state.duration,
      bufferedAhead: undefined, buffering: false };
    this.support.update(this.current, this.state, this.mode);
    this.publish();
  }

  private notifyObservers(): void {
    this.observers.forEach((observer: (snapshot: PlaybackSnapshot) => void) => {
      try { observer(this.snapshot()); } catch (_) { hilog.warn(0, 'SimplePlayback', 'Playback observer failed'); }
    });
  }

  private publish(): void {
    this.notifyObservers();
  }
}

export const playbackRuntime = new PlaybackRuntime();
