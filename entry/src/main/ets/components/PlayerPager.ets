import { ThemePalette, darkTheme } from '../theme/MusicTheme';
import { QueueTarget, resolveSwipe, planSlotRotation } from '../utils/PlaybackPaging';
import { LyricsDocument } from '../model/Lyrics';
import { Track } from '../model/Track';
import { PlayerSongPage } from './PlayerSongPage';

// One rendered page. `id` follows the song across window rotations so the cover
// Image instance that is already on screen keeps its identity; `position` is
// only where the page currently sits (0 = previous, 1 = current, 2 = next).
@Observed
export class PlayerPageSlot {
  id: number;
  position: number;
  target: QueueTarget;

  constructor(id: number, position: number, target: QueueTarget) {
    this.id = id;
    this.position = position;
    this.target = target;
  }
}

@Component
struct PlayerSlotView {
  @ObjectLink slot: PlayerPageSlot;
  @Prop colors: ThemePalette = darkTheme;
  @Prop pageOffset: number = 0;
  @Prop pageHeight: number = 0;
  @Prop favorites: string[] = [];
  @Prop favoritePending: string[] = [];
  @Prop lyrics: LyricsDocument | undefined = undefined;
  @Prop lyricsLoading: boolean = false;
  @Prop playbackPosition: number = 0;
  @Prop modeLabel: string = '列表循环';
  @Prop sleepBadge: string = '';
  @Prop playbackFailed: boolean = false;
  @Prop coverEdge: number = 240;
  @Prop bottomPadding: number = 98;
  @Prop compact: boolean = false;
  onFavorite: () => void = () => {};
  onQueue: () => void = () => {};
  onLyrics: () => void = () => {};
  onMode: () => void = () => {};
  onRetry: () => void = () => {};
  onOpenArtist: () => void = () => {};
  onOpenAlbum: () => void = () => {};
  onOpenTimer: () => void = () => {};

  build() {
    Column() {
      PlayerSongPage({
        label: this.slot.position === 1 ? '正在聆听' : (this.slot.position === 0 ? '上一首' : '下一首'),
        title: this.slot.target.track.title,
        artist: this.slot.target.track.artist,
        album: this.slot.target.track.album,
        cover: this.slot.target.track.cover,
        favorite: this.favorites.indexOf(this.slot.target.track.id) >= 0,
        favoriteBusy: this.favoritePending.indexOf(this.slot.target.track.id) >= 0,
        // Lyrics belong to the centre page only; neighbours keep the same
        // block height with the empty state.
        lyrics: this.slot.position === 1 ? this.lyrics : undefined,
        lyricsLoading: this.slot.position === 1 ? this.lyricsLoading : false,
        playbackPosition: this.slot.position === 1 ? this.playbackPosition : 0,
        colors: this.colors,
        modeLabel: this.modeLabel,
        sleepBadge: this.slot.position === 1 ? this.sleepBadge : '',
        playbackFailed: this.slot.position === 1 ? this.playbackFailed : false,
        coverEdge: this.coverEdge,
        bottomPadding: this.bottomPadding,
        compact: this.compact,
        onFavorite: () => this.onFavorite(),
        onQueue: () => this.onQueue(),
        onLyrics: () => { if (this.slot.position === 1) { this.onLyrics(); } },
        onMode: () => this.onMode(),
        onRetry: () => { if (this.slot.position === 1) { this.onRetry(); } },
        onOpenArtist: () => this.onOpenArtist(),
        onOpenAlbum: () => this.onOpenAlbum(),
        onOpenTimer: () => this.onOpenTimer()
      })
    }
    .width('100%').height('100%')
    .translate({ y: this.pageOffset + (this.slot.position - 1) * this.pageHeight })
  }
}

// Vertical paging container for the listening tab. The finger moves the whole
// song body (artwork, metadata, controls); releasing past a distance/velocity
// threshold slides the neighbour page in, and only then commits that page to
// the runtime. Snapping back never touches playback.
//
// After a commit the offset is NOT reset immediately. It stays at +/-pageHeight
// until the parent publishes the new window; the same update rotates the slots
// and resets the offset together, so the committed page keeps its component and
// its already-decoded artwork instead of remounting into the centre slot.
@Component
export struct PlayerPager {
  @Prop colors: ThemePalette = darkTheme;
  // Watched directly on the data (not on a separate version prop) so the
  // rotation always sees the exact window that arrived with the update.
  @Prop @Watch('onWindowChange') pages: QueueTarget[] = [];
  @Prop favorites: string[] = [];
  @Prop favoritePending: string[] = [];
  @Prop lyrics: LyricsDocument | undefined = undefined;
  @Prop lyricsLoading: boolean = false;
  @Prop playbackPosition: number = 0;
  @Prop modeLabel: string = '列表循环';
  @Prop sleepBadge: string = '';
  @Prop playbackFailed: boolean = false;
  @Prop coverEdge: number = 240;
  @Prop bottomPadding: number = 98;
  @Prop compact: boolean = false;
  @Prop pagingEnabled: boolean = true;
  // Returns true only when the runtime accepted the target. A rejected commit
  // (stale gesture / already-current page) must snap back silently.
  onCommit: (target: QueueTarget) => boolean = () => false;
  onFavorite: (track: Track) => void = () => {};
  onQueue: () => void = () => {};
  onLyrics: () => void = () => {};
  onMode: () => void = () => {};
  onRetry: () => void = () => {};
  onOpenArtist: (track: Track) => void = () => {};
  onOpenAlbum: (track: Track) => void = () => {};
  onOpenTimer: () => void = () => {};
  onResize: (height: number, width: number) => void = () => {};

  @State private slots: PlayerPageSlot[] = [];
  @State private pageOffset: number = 0;
  @State private pageHeight: number = 0;
  private dragOrigin: number = 0;
  private lastMoveAt: number = 0;
  private sampleVelocity: number = 0;
  private dragging: boolean = false;
  private ignoringDrag: boolean = false;
  private animating: boolean = false;
  private animationEpoch: number = 0;
  private gestureNext: QueueTarget | undefined = undefined;
  private gesturePrev: QueueTarget | undefined = undefined;
  private gestureWindow: string = '';
  private pendingDirection: number = 0;
  private watchdog: number = -1;

  aboutToAppear(): void {
    this.buildSlots();
  }

  private buildSlots(): void {
    const next: PlayerPageSlot[] = [];
    for (let i = 0; i < this.pages.length; i++) {
      next.push(new PlayerPageSlot(i, i, this.pages[i]));
    }
    this.slots = next;
  }

  private slotAt(position: number): PlayerPageSlot | undefined {
    for (let i = 0; i < this.slots.length; i++) {
      if (this.slots[i].position === position) { return this.slots[i]; }
    }
    return undefined;
  }

  // Rotates slot roles in place. The three @ObjectLink children (and therefore
  // their Image instances) are never re-created or reordered: the page that was
  // swiped in keeps its target and simply moves from the neighbour position to
  // the centre position. Only the far, off-screen slot receives a new target.
  private rotateSlots(direction: number): void {
    const plan = planSlotRotation(this.slots, this.pages, direction);
    if (!plan.length) { this.buildSlots(); return; }
    for (let i = 0; i < this.slots.length && i < plan.length; i++) {
      // Always take the fresh target object: even when the key is unchanged
      // (same queue position), the new generation must reach the slot or the
      // next gesture's captured neighbour would be rejected as stale.
      this.slots[i].position = plan[i].position;
      this.slots[i].target = plan[i].target;
    }
  }

  private onWindowChange(): void {
    if (this.watchdog >= 0) { clearTimeout(this.watchdog); this.watchdog = -1; }
    const direction = this.pendingDirection;
    this.pendingDirection = 0;
    ++this.animationEpoch;
    if (this.dragging) { this.ignoringDrag = true; this.dragging = false; }
    this.rotateSlots(direction);
    // Same state update as the slot rotation: the committed page keeps its
    // visual position because position shift and offset reset cancel out.
    this.pageOffset = 0;
    this.animating = false;
  }

  private onPanStart(): void {
    if (this.animating || !this.pagingEnabled || this.pageHeight <= 0) {
      this.ignoringDrag = true;
      return;
    }
    this.ignoringDrag = false;
    this.dragging = true;
    this.dragOrigin = this.pageOffset;
    this.sampleVelocity = 0;
    this.lastMoveAt = Date.now();
    // Capture the exact candidates now: a later window change must not make
    // the released gesture commit whatever happens to sit in that slot.
    const previous = this.slotAt(0);
    const next = this.slotAt(2);
    this.gesturePrev = previous ? previous.target : undefined;
    this.gestureNext = next ? next.target : undefined;
    this.gestureWindow = this.windowSignature();
  }

  private onPanUpdate(offsetY: number): void {
    if (this.ignoringDrag || !this.pagingEnabled) { return; }
    const limit = this.pageHeight * 1.15;
    const next = Math.max(-limit, Math.min(limit, this.dragOrigin + offsetY));
    const now = Date.now();
    const elapsed = Math.max(1, now - this.lastMoveAt);
    this.sampleVelocity = (next - this.pageOffset) / elapsed * 1000;
    this.pageOffset = next;
    this.lastMoveAt = now;
  }

  private onPanEnd(offsetY: number): void {
    if (this.ignoringDrag) { this.ignoringDrag = false; this.dragging = false; return; }
    this.dragging = false;
    if (!this.pagingEnabled) { this.settle(0); return; }
    const limit = this.pageHeight * 1.15;
    this.pageOffset = Math.max(-limit, Math.min(limit, this.dragOrigin + offsetY));
    const idle = Date.now() - this.lastMoveAt;
    this.settle(resolveSwipe(this.pageOffset, idle > 80 ? 0 : this.sampleVelocity, this.pageHeight));
  }

  private onPanCancel(): void {
    if (this.ignoringDrag) { this.ignoringDrag = false; this.dragging = false; return; }
    this.dragging = false;
    this.settle(0);
  }

  private windowSignature(): string {
    let signature = '';
    for (let i = 0; i < this.pages.length; i++) { signature += this.pages[i].key + '|'; }
    return signature;
  }

  private commitSettled(direction: number, epoch: number): void {
    if (epoch !== this.animationEpoch) { return; }
    const target = direction > 0 ? this.gestureNext : this.gesturePrev;
    if (!target || this.windowSignature() !== this.gestureWindow) {
      this.pageOffset = 0;
      this.animating = false;
      return;
    }
    this.pendingDirection = direction;
    const accepted = this.onCommit(target);
    if (!accepted) {
      this.pendingDirection = 0;
      this.pageOffset = 0;
      this.animating = false;
      return;
    }
    // Keep the settled page on screen until the parent publishes the rotated
    // window. The watchdog only recovers a lost update; it is not timing glue.
    if (this.watchdog >= 0) { clearTimeout(this.watchdog); }
    this.watchdog = setTimeout(() => {
      this.watchdog = -1;
      if (this.animating) {
        this.pendingDirection = 0;
        this.animating = false;
        this.pageOffset = 0;
      }
    }, 600);
  }

  private settle(direction: number): void {
    if (this.pageHeight <= 0) { this.pageOffset = 0; return; }
    const epoch = ++this.animationEpoch;
    this.animating = true;
    if (direction === 0) {
      if (Math.abs(this.pageOffset) < 0.5) { this.pageOffset = 0; this.animating = false; return; }
      animateTo({ duration: 180, curve: Curve.Friction, onFinish: () => {
        if (epoch !== this.animationEpoch) { return; }
        this.animating = false;
        this.pageOffset = 0;
      } }, () => { this.pageOffset = 0; });
      return;
    }
    const targetPage = -direction * this.pageHeight;
    if (Math.abs(this.pageOffset - targetPage) < 0.5) {
      // Already at the target (a very long drag): commit without waiting for
      // an animation frame that would not change anything.
      this.commitSettled(direction, epoch);
      return;
    }
    animateTo({ duration: 200, curve: Curve.Friction, onFinish: () => {
      this.commitSettled(direction, epoch);
    } }, () => { this.pageOffset = targetPage; });
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      ForEach(this.slots, (slot: PlayerPageSlot) => {
        PlayerSlotView({
          slot: slot,
          pageOffset: this.pageOffset,
          pageHeight: this.pageHeight,
          favorites: this.favorites, favoritePending: this.favoritePending,
          lyrics: this.lyrics, lyricsLoading: this.lyricsLoading, playbackPosition: this.playbackPosition,
          colors: this.colors,
          modeLabel: this.modeLabel,
          sleepBadge: this.sleepBadge,
          playbackFailed: this.playbackFailed,
          coverEdge: this.coverEdge,
          bottomPadding: this.bottomPadding,
          compact: this.compact,
          onFavorite: () => this.onFavorite(slot.target.track),
          onQueue: () => this.onQueue(),
          onLyrics: () => this.onLyrics(),
          onMode: () => this.onMode(),
          onRetry: () => this.onRetry(),
          onOpenArtist: () => this.onOpenArtist(slot.target.track),
          onOpenAlbum: () => this.onOpenAlbum(slot.target.track),
          onOpenTimer: () => this.onOpenTimer()
        })
      }, (slot: PlayerPageSlot) => slot.id.toString())
    }
    .width('100%').height('100%').clip(true)
    .onAreaChange((oldArea: Area, newArea: Area) => {
      const height = Number(newArea.height);
      const width = Number(newArea.width);
      if (height > 0 && Math.abs(height - this.pageHeight) > 0.5) { this.pageHeight = height; }
      this.onResize(height, width);
    })
    .gesture(PanGesture({ direction: PanDirection.Vertical, distance: 8 })
      .onActionStart(() => this.onPanStart())
      .onActionUpdate((event: GestureEvent) => this.onPanUpdate(event.offsetY))
      .onActionEnd((event: GestureEvent) => this.onPanEnd(event.offsetY))
      .onActionCancel(() => this.onPanCancel()))
  }
}
