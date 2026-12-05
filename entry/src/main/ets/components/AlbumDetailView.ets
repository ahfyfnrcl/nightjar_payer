import { Album } from '../model/Library';
import { Track } from '../model/Track';
import { ThemePalette, darkTheme } from '../theme/MusicTheme';
import { formatTime } from '../utils/MusicUtils';
import { CoverArt } from './CoverArt';

// Stateless album presentation shared by Library and My Library destinations.
// Fetching, navigation and playback remain owned by their respective runtimes.
@Component
export struct AlbumDetailView {
  @StorageProp('palette') palette: ThemePalette = darkTheme;
  @StorageProp('playerBottomInsetPx') bottomInsetPx: number = 0;
  @Prop album: Album | undefined = undefined;
  @Prop tracks: Track[] = [];
  @Prop loading: boolean = false;
  @Prop warning: string = '';
  @Prop topInset: number = 0;
  @Prop currentTrackId: string = '';
  @Prop starred: boolean = false;
  @Prop starBusy: boolean = false;
  scroller: Scroller = new Scroller();
  onPlay: (track: Track, queue: Track[], index?: number) => void = () => {};
  onShufflePlay: () => void = () => {};
  onToggleStar: () => void = () => {};
  onTrackMore: (track: Track) => void = () => {};
  onRetry: () => void = () => {};
  private heroHeight(): number { return this.topInset + 284; }

  @Builder
  private albumHero() {
    Stack() {
      // Use only the actual album artwork. Missing art keeps a neutral backdrop.
      if (this.album?.cover) {
        Image(this.album.cover).width('100%').height('100%').objectFit(ImageFit.Cover)
          .blur(32).opacity(0.55)
      }
      Column().width('100%').height('100%')
        .linearGradient({ angle: 180, colors: [[this.palette.heroScrimTop, 0], [this.palette.heroScrimMid, 0.4], [this.palette.background, 1]] })
      Row({ space: 16 }) {
        CoverArt({ source: this.album?.cover || '', edge: 132, radius: 12 })
        Column({ space: 8 }) {
          Text('专辑').fontSize(10).fontColor(this.palette.textSecondary)
          Text(this.album?.title || '专辑').fontSize(23).fontWeight(FontWeight.Bold).fontColor(this.palette.textPrimary)
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
          Text(this.album?.artist || '').fontSize(13).fontColor(this.palette.textSecondary)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
          Text(`${this.album?.songCount || this.tracks.length} 首歌曲 · ${formatTime(this.album?.duration || 0)}`)
            .fontSize(11).fontColor(this.palette.textSecondary).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          Row({ space: 8 }) {
            Button({ type: ButtonType.Normal }) {
              Row({ space: 6 }) {
                Image($r('app.media.ic_play')).width(16).height(16).fillColor(this.palette.onPrimary)
                Text('播放全部').fontSize(12).fontWeight(FontWeight.Medium).fontColor(this.palette.onPrimary)
              }.alignItems(VerticalAlign.Center)
            }.id('album-play-all').width(106).height(36).padding({ left: 14, right: 16 }).borderRadius(18)
              .backgroundColor(this.palette.primary).enabled(this.tracks.length > 0)
              .accessibilityText('播放整张专辑 ' + (this.album?.title || ''))
              .onClick(() => this.onPlay(this.tracks[0], this.tracks, 0))
            Button({ type: ButtonType.Circle }) {
              Image($r('app.media.ic_shuffle')).width(16).height(16).fillColor(this.palette.textPrimary)
            }.width(36).height(36).backgroundColor(this.palette.surfaceRaised).enabled(this.tracks.length > 0)
              .accessibilityText('随机播放专辑')
              .onClick(() => this.onShufflePlay())
            Button({ type: ButtonType.Circle }) {
              Image($r('app.media.ic_heart_filled')).width(17).height(17)
                .fillColor(this.starred ? this.palette.tintAccent : this.palette.textMuted)
            }.width(36).height(36).backgroundColor(this.palette.surfaceRaised)
              .enabled(!this.starBusy && !!this.album).opacity(this.starBusy ? 0.5 : 1)
              .accessibilityText(this.starred ? '取消收藏专辑' : '收藏专辑')
              .onClick(() => this.onToggleStar())
          }.alignItems(VerticalAlign.Center)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      }.width('100%').height('100%')
        .padding({ left: 20, right: 20, top: this.topInset + 76, bottom: 24 })
    }.id('library-album-hero').width('100%').height(this.heroHeight())
      .backgroundColor(this.palette.background).clip(true)
  }

  build() {
    Scroll(this.scroller) {
      Column() {
        this.albumHero()
        Column({ space: 8 }) {
          Row() {
            Text('歌曲').fontSize(18).fontWeight(FontWeight.Bold).fontColor(this.palette.textPrimary)
            Blank()
            if (this.tracks.length) { Text(`${this.tracks.length} 首`).fontSize(11).fontColor(this.palette.textTertiary) }
          }.width('100%').padding({ bottom: 6 })
          if (this.loading) {
            Row() { Blank(); LoadingProgress().width(28).height(28).color(this.palette.accent); Blank() }.width('100%')
          }
          if (this.warning) {
            Text(this.warning).fontSize(12).fontColor(this.palette.warning)
            Button('重试').fontSize(12).fontColor(this.palette.textSecondary).backgroundColor(this.palette.surfaceRaised).onClick(() => this.onRetry())
          }
          ForEach(this.tracks, (track: Track, index: number) => {
            Row({ space: 12 }) {
              Text(this.currentTrackId === track.id ? '♫' : (index + 1).toString().padStart(2, '0'))
                .fontSize(11).fontColor(this.currentTrackId === track.id ? this.palette.accent : this.palette.textMuted).width(22)
              CoverArt({ source: track.cover, edge: 40, radius: 6 })
              Column({ space: 5 }) {
                Text(track.title).fontSize(14)
                  .fontColor(this.currentTrackId === track.id ? this.palette.accent : this.palette.textPrimary)
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
                Text(track.artist).fontSize(10).fontColor(this.palette.textTertiary).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
              }.layoutWeight(1).alignItems(HorizontalAlign.Start)
              Text(formatTime(track.duration)).fontSize(10).fontColor(this.palette.textTertiary)
              Button({ type: ButtonType.Circle }) {
                Image($r('app.media.ic_more')).width(16).height(16).fillColor(this.palette.textMuted)
              }.width(32).height(32).backgroundColor(Color.Transparent)
                .accessibilityText('更多操作 ' + track.title)
                .onClick(() => this.onTrackMore(track))
            }.width('100%').padding({ top: 10, bottom: 10 })
              .border({ width: { bottom: 0.5 }, color: this.palette.divider })
              .onClick(() => this.onPlay(track, this.tracks, index))
          }, (track: Track) => track.id)
        }.width('100%').alignItems(HorizontalAlign.Start).padding({ left: 20, right: 20, top: 12, bottom: 84 + this.getUIContext().px2vp(this.bottomInsetPx) })
      }.width('100%').alignItems(HorizontalAlign.Start)
    }.id('library-album-scroll').width('100%').height(LayoutPolicy.matchParent)
      .align(Alignment.TopStart).scrollBar(BarState.Off)
      .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP])
  }

}
