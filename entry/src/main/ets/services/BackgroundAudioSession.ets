import { common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { avSession } from '@kit.AVSessionKit';
import { image } from '@kit.ImageKit';
import { KeyEvent, KeyCode, Action } from '@kit.InputKit';
import { MediaArtwork } from './MediaArtwork';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Track } from '../model/Track';
import { PlaybackState } from './MusicPlayer';
import { BackgroundPlaybackError } from './PlaybackError';

export interface MediaCommands {
  play: () => void;
  pause: () => void;
  toggle: () => void;
  next: () => void;
  previous: () => void;
  seek: (position: number) => void;
  stop: () => void;
  // The controller reports its own current icon, not a target. The runtime
  // advances its own mode cycle and reports the result back.
  cycleMode: () => void;
}

// Owned by the Ability, not a page. Only decoded cover pixels, never cover
// URLs or authentication data, are placed into AVSession metadata or logs.
export class BackgroundAudioSession {
  onCancelled: () => void = () => {};
  private context: common.UIAbilityContext | undefined = undefined;
  private session: avSession.AVSession | undefined = undefined;
  private launchAgent: WantAgent | undefined = undefined;
  private running: boolean = false;
  private active: boolean = false;
  private stopping: boolean = false;
  private listening: boolean = false;
  private serial: Promise<void> = Promise.resolve();
  private trackKey: string = '';
  private metadataDuration: number = -1;
  private assetNumber: number = 0;
  private playbackVersion: number = 0;
  private artworkGeneration: number = 0;
  private artworkLoader: MediaArtwork = new MediaArtwork();
  private artwork: image.PixelMap | undefined = undefined;
  private placeholder: image.PixelMap | undefined = undefined;
  private metadataTrack: Track | undefined = undefined;
  private artworkWork: Promise<void> = Promise.resolve();
  private lastMediaKey: number = -1;
  private lastMediaKeyTime: number = -1;
  private lastReport: number = 0;
  private lastState: string = '';
  private lastMode: number = -1;
  private commands: MediaCommands;
  private readonly cancelListener = (info: backgroundTaskManager.ContinuousTaskCancelInfo): void => {
    const unexpected = this.running && !this.stopping;
    this.running = false;
    if (unexpected) {
      hilog.warn(0, 'SimplePlayback', 'Background task cancelled, reason=%{public}d', info.reason);
      this.onCancelled();
    }
  };

  constructor(commands: MediaCommands) { this.commands = commands; }

  configure(context: common.UIAbilityContext): void {
    this.context = context;
    if (!this.listening) {
      try {
        backgroundTaskManager.on('continuousTaskCancel', this.cancelListener);
        this.listening = true;
      } catch (_) { /* Playback can still request a task without this optional observer. */ }
    }
  }

  begin(track: Track): Promise<void> {
    this.serial = this.serial.catch(() => {}).then(async () => {
      try {
        await this.initialize();
        await this.metadata(track, track.duration);
        if (!this.active && this.session) { await this.session.activate(); this.active = true; }
        if (!this.running) {
          if (!this.context || !this.launchAgent) { throw new Error('Missing audio context'); }
          await backgroundTaskManager.startBackgroundRunning(this.context,
            backgroundTaskManager.BackgroundMode.AUDIO_PLAYBACK, this.launchAgent);
          this.running = true;
          this.lastState = '';
          hilog.info(0, 'SimplePlayback', 'Audio background task started');
        }
      } catch (error) {
        const code = (error as BusinessError).code || 0;
        hilog.error(0, 'SimplePlayback', 'Audio background initialization failed, code=%{public}d', code);
        throw new BackgroundPlaybackError(`后台音频服务启动失败（${code}），请检查媒体通知权限后重试`);
      }
    });
    return this.serial;
  }

  update(track: Track | undefined, state: PlaybackState, mode: number, force: boolean = false): void {
    if (!this.session || state.completed) { return; }
    const key = `${state.playing}:${state.loading}`;
    const now = Date.now();
    // Explicit pause/play transitions must never be hidden by the one-second
    // timeUpdate throttle; otherwise the system card can keep the old icon.
    if (!force && key === this.lastState && mode === this.lastMode && now - this.lastReport < 1000) { return; }
    this.lastReport = now;
    this.lastState = key;
    this.lastMode = mode;
    const version = ++this.playbackVersion;
    this.serial = this.serial.catch(() => {}).then(async () => {
      if (!this.session || version !== this.playbackVersion) { return; }
      let synced = false;
      try {
        if (track) { await this.metadata(track, state.duration || track.duration); }
        if (version !== this.playbackVersion || !this.session) { return; }
        const loopMode = mode === 1 ? avSession.LoopMode.LOOP_MODE_SINGLE :
          mode === 2 ? avSession.LoopMode.LOOP_MODE_SHUFFLE : avSession.LoopMode.LOOP_MODE_LIST;
        const playbackState: avSession.AVPlaybackState = {
          state: state.loading ? avSession.PlaybackState.PLAYBACK_STATE_BUFFERING :
            state.playing ? avSession.PlaybackState.PLAYBACK_STATE_PLAY : avSession.PlaybackState.PLAYBACK_STATE_PAUSE,
          position: { elapsedTime: Math.max(0, state.position), updateTime: Date.now() }, loopMode
        };
        // The system rejects speed=0 with 401 (state not valid). Omit speed when
        // paused or buffering; send 1.0 only while actually playing.
        if (state.playing) { playbackState.speed = 1; }
        await this.session.setAVPlaybackState(playbackState);
        synced = true;
      } catch (error) {
        hilog.warn(0, 'SimplePlayback', 'Media state synchronization failed, code=%{public}d', (error as BusinessError).code || 0);
      }
      if (!state.playing && !state.loading) {
        // Stopping the background task can race with the media card refresh.
        // Always relinquish the task, then make PAUSE the final state command so
        // the control center renders the play button rather than stale pause bars.
        await this.stopTask();
        if (synced && version === this.playbackVersion && this.session) {
          try {
            // Minimal final pause state mirrors the official AVSession example.
            await this.session.setAVPlaybackState({ state: avSession.PlaybackState.PLAYBACK_STATE_PAUSE });
          } catch (error) { hilog.warn(0, 'SimplePlayback', 'Paused media state reassertion failed, code=%{public}d', (error as BusinessError).code || 0); }
        }
      }
    });
  }

  stop(): Promise<void> {
    ++this.playbackVersion; ++this.artworkGeneration; this.artworkLoader.cancel();
    this.serial = this.serial.catch(() => {}).then(async () => {
      await this.stopTask();
      if (this.session) {
        try { await this.session.setAVPlaybackState({ state: avSession.PlaybackState.PLAYBACK_STATE_STOP }); } catch (_) {}
        try { await this.session.deactivate(); } catch (_) {}
      }
      this.active = false;
      this.lastState = '';
      if (this.artwork) { try { await this.artwork.release(); } catch (_) {} this.artwork = undefined; }
      this.metadataTrack = undefined; this.trackKey = ''; this.metadataDuration = -1;
    });
    return this.serial;
  }

  async destroy(): Promise<void> {
    await this.stop();
    if (this.session) { try { await this.session.destroy(); } catch (_) {} }
    this.session = undefined;
    if (this.placeholder) { try { await this.placeholder.release(); } catch (_) {} this.placeholder = undefined; }
    this.launchAgent = undefined;
    this.context = undefined;
    this.trackKey = '';
    this.metadataDuration = -1;
    if (this.listening) {
      try { backgroundTaskManager.off('continuousTaskCancel', this.cancelListener); } catch (_) {}
      this.listening = false;
    }
  }

  async flush(): Promise<void> { await this.serial.catch(() => {}); }
  async flushArtwork(): Promise<void> { await this.artworkWork; await this.flush(); }

  private async initialize(): Promise<void> {
    if (this.session) { return; }
    if (!this.context) { throw new Error('Missing Ability context'); }
    this.launchAgent = await wantAgent.getWantAgent({
      wants: [{ bundleName: this.context.abilityInfo.bundleName, abilityName: this.context.abilityInfo.name }],
      operationType: wantAgent.OperationType.START_ABILITY,
      requestCode: 100,
      wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
    });
    const session = await avSession.createAVSession(this.context, 'SimpleMusic', 'audio');
    this.session = session;
    let ready = false;
    try {
      session.on('play', () => this.dispatch('play', this.commands.play));
      session.on('pause', () => this.dispatch('pause', this.commands.pause));
      session.on('handleKeyEvent', (event: KeyEvent) => this.mediaKey(event));
      session.on('playNext', () => this.commands.next());
      session.on('playPrevious', () => this.commands.previous());
      session.on('seek', (position: number) => this.commands.seek(position));
      session.on('stop', () => this.dispatch('stop', this.commands.stop));
      session.on('setLoopMode', (mode: avSession.LoopMode) => {
        // The callback carries the controller's current icon state, not the
        // requested one, so applying it would be a no-op. Advance the app's own
        // cycle instead and let update() publish the resulting LoopMode.
        hilog.info(0, 'SimplePlayback', 'System loop mode tapped, reported=%{public}d', mode);
        this.commands.cycleMode();
      });
      this.placeholder = await this.artworkLoader.placeholder();
      await session.setBackgroundPlayMode(avSession.BackgroundPlayMode.ENABLE_BACKGROUND_PLAY);
      await session.setLaunchAbility(this.launchAgent);
      ready = true;
    } finally {
      if (!ready) {
        try { await session.destroy(); } catch (_) {}
        this.session = undefined;
        if (this.placeholder) { try { await this.placeholder.release(); } catch (_) {} this.placeholder = undefined; }
        this.launchAgent = undefined;
      }
    }
  }

  private dispatch(name: string, action: () => void): void {
    hilog.info(0, 'SimplePlayback', 'System media command=%{public}s', name);
    try { action(); } catch (_) { hilog.warn(0, 'SimplePlayback', 'System media command dispatch failed'); }
  }

  private mediaKey(event: KeyEvent): void {
    if (event.action === Action.UP || event.action === Action.CANCEL) { this.lastMediaKey = -1; this.lastMediaKeyTime = -1; return; }
    if (event.action !== Action.DOWN) { return; }
    const code = event.key.code;
    if (event.key.pressedTime > 0 && this.lastMediaKey === code && this.lastMediaKeyTime === event.key.pressedTime) { return; }
    this.lastMediaKey = code; this.lastMediaKeyTime = event.key.pressedTime;
    if (code === KeyCode.KEYCODE_MEDIA_PLAY_PAUSE || code === KeyCode.KEYCODE_PLAYPAUSE) { this.dispatch('toggle-key', this.commands.toggle); }
    else if (code === KeyCode.KEYCODE_MEDIA_PLAY) { this.dispatch('play-key', this.commands.play); }
    else if (code === KeyCode.KEYCODE_MEDIA_PAUSE) { this.dispatch('pause-key', this.commands.pause); }
    else if (code === KeyCode.KEYCODE_MEDIA_STOP) { this.dispatch('stop-key', this.commands.stop); }
    else if (code === KeyCode.KEYCODE_MEDIA_NEXT) { this.dispatch('next-key', this.commands.next); }
    else if (code === KeyCode.KEYCODE_MEDIA_PREVIOUS) { this.dispatch('previous-key', this.commands.previous); }
  }

  private metadataValue(track: Track, duration: number): avSession.AVMetadata {
    return { assetId: 'nightjar-' + this.assetNumber, title: track.title, artist: track.artist,
      album: track.album, duration, mediaImage: this.artwork || this.placeholder };
  }

  private async metadata(track: Track, duration: number): Promise<void> {
    if (!this.session) { return; }
    const safeDuration = Number.isFinite(duration) ? Math.max(0, duration) : 0;
    const changed = track.id !== this.trackKey || track.cover !== this.metadataTrack?.cover;
    if (!changed && safeDuration === this.metadataDuration) { return; }
    if (track.id !== this.trackKey) { this.assetNumber++; }
    const previous = this.artwork;
    if (changed) { ++this.artworkGeneration; this.artworkLoader.cancel(); this.artwork = undefined; }
    const generation = this.artworkGeneration;
    try { await this.session.setAVMetadata(this.metadataValue(track, safeDuration)); }
    catch (error) { this.artwork = previous; throw error as Error; }
    this.trackKey = track.id; this.metadataDuration = safeDuration; this.metadataTrack = track;
    if (changed) {
      if (previous) { try { await previous.release(); } catch (_) {} }
      if (generation === this.artworkGeneration) { this.loadArtwork(track, generation); }
    }
  }

  private loadArtwork(track: Track, generation: number): void {
    // This download/decoder runs outside the playback/session command queues.
    this.artworkWork = this.artworkLoader.load(track).then(async (pixels: image.PixelMap | undefined) => {
      if (!pixels) { return; }
      this.serial = this.serial.catch(() => {}).then(async () => {
        if (!this.session || generation !== this.artworkGeneration || this.trackKey !== track.id || !this.metadataTrack) {
          try { await pixels.release(); } catch (_) {} return;
        }
        const previous = this.artwork;
        this.artwork = pixels;
        try {
          await this.session.setAVMetadata(this.metadataValue(this.metadataTrack, this.metadataDuration));
          if (previous) { try { await previous.release(); } catch (_) {} }
        } catch (_) {
          this.artwork = previous;
          try { await pixels.release(); } catch (_) {}
          hilog.warn(0, 'SimplePlayback', 'Media artwork synchronization failed');
        }
      });
      await this.serial;
    }).catch(() => { hilog.warn(0, 'SimplePlayback', 'Media artwork unavailable'); });
  }

  private async stopTask(): Promise<void> {
    if (!this.running || !this.context) { return; }
    this.stopping = true;
    try {
      await backgroundTaskManager.stopBackgroundRunning(this.context);
      hilog.info(0, 'SimplePlayback', 'Audio background task stopped');
    } catch (_) { hilog.warn(0, 'SimplePlayback', 'Audio background task stop request failed'); }
    finally { this.running = false; this.stopping = false; }
  }
}
