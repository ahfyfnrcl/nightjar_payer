import { ThemePalette, darkTheme } from '../theme/MusicTheme';
import { LyricsDocument } from '../model/Lyrics';
import { activeLyricIndex } from '../utils/LyricsUtils';
import { CoverArt } from './CoverArt';

// One page of the vertical song pager. It reads only its own props, so a
// neighbouring preview never displays the currently playing song by accident,
// and the artwork failure state belongs to this song/page only.
@Component
export struct PlayerSongPage {
  // Playback-page semantic colours; the parent derives them from the backdrop
  // so other tabs keep AppStorage('palette').
  @Prop colors: ThemePalette = darkTheme;
  @Prop label: string = '正在聆听';
  @Prop title: string = '';
  @Prop artist: string = '';
  @Prop album: string = '';
  @Prop cover: string = '';
  @Prop favorite: boolean = false;
  @Prop favoriteBusy: boolean = false;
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

  @Builder
  private control(icon: Resource, label: string, action: () => void, size: number = 28) {
    Button() {
      Image(icon).width(size).height(size).fillColor(this.colors.textSecondary).opacity(0.88)
    }
    .width(44).height(44).backgroundColor(Color.Transparent)
    .accessibilityText(label)
    .onClick(action)
  }

  private lyricIndex(): number { return activeLyricIndex(this.lyrics, this.playbackPosition); }

  private lyricLine(offset: number): string {
    const document = this.lyrics;
    if (!document || document.instrumental || !document.lines.length) { return ''; }
    const index = this.lyricIndex();
    const at = index < 0 ? offset : index + offset;
    const line = document.lines[at];
    return line ? line.text : '';
  }

  private lyricHighlighted(): boolean {
    return !!this.lyrics && this.lyrics.synced && this.lyricIndex() >= 0;
  }

  private hasLyrics(): boolean {
    return !!this.lyrics && !this.lyrics.instrumental && this.lyrics.lines.length > 0;
  }

  build() {
    Column() {
      CoverArt({ source: this.cover, edge: this.coverEdge, radius: 14 })
        .margin({ top: this.compact ? 2 : 12 })
        .accessibilityText(this.album ? this.album + '，专辑封面' : '默认音乐封面')
        .onClick(() => { if (this.album && this.album !== '在线电台') { this.onOpenAlbum(); } })
      // Inline lyric preview: the current line plus the next one. Tapping it
      // opens the full lyrics sheet; a track without lyrics keeps the same
      // block height so the page never jumps between songs.
      Column({ space: 5 }) {
        if (this.lyricsLoading) {
          Text('正在加载歌词…').fontSize(this.compact ? 12 : 14).fontColor(this.colors.textTertiary)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
        } else if (this.lyrics?.instrumental) {
          Text('纯音乐').fontSize(this.compact ? 15 : 18).fontColor(this.colors.textSecondary)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
        } else if (this.hasLyrics()) {
          Text(this.lyricLine(0) || '♪')
            .fontSize(this.compact ? 15 : 19).fontWeight(FontWeight.Medium)
            .fontColor(this.lyricHighlighted() ? this.colors.accent : this.colors.textSecondary)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
          Text(this.lyricLine(1) || ' ')
            .fontSize(this.compact ? 11 : 14).fontColor(this.colors.textMuted)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
        } else {
          Text('暂无歌词').fontSize(this.compact ? 13 : 15).fontColor(this.colors.textTertiary)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
        }
      }
      .width('100%').height(this.compact ? 46 : 56)
      .justifyContent(FlexAlign.Center).alignItems(HorizontalAlign.Start)
      .margin({ top: this.compact ? 8 : 14 })
      .onClick(() => this.onLyrics())
      .accessibilityText('歌词，点击查看完整歌词')
      Column({ space: this.compact ? 6 : 10 }) {
        Row({ space: 8 }) {
          Text(this.title || '未命名歌曲').fontSize(this.compact ? 21 : 25).fontWeight(FontWeight.Bold)
            .fontColor(this.colors.textPrimary).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
        }.width('100%')
        Row({ space: 6 }) {
          Row({ space: 4 }) {
            Text(this.artist || '未知歌手').fontSize(this.compact ? 13 : 15).fontColor(this.colors.textSecondary)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).constraintSize({ maxWidth: '58%' })
              .onClick(() => { if (this.artist && this.artist !== '未知歌手' && this.artist !== '电台直播') { this.onOpenArtist(); } })
            if (this.album && this.album !== '在线电台' && this.album !== '未知专辑') {
              Text('·').fontSize(this.compact ? 12 : 14).fontColor(this.colors.textMuted)
              Text(this.album).fontSize(this.compact ? 12 : 13).fontColor(this.colors.textTertiary)
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
                .onClick(() => this.onOpenAlbum())
            }
          }.layoutWeight(1)
          if (this.sleepBadge) {
            Text(this.sleepBadge).fontSize(10).fontColor(this.colors.accent)
              .padding({ left: 7, right: 7, top: 3, bottom: 3 }).borderRadius(10)
              .backgroundColor(this.colors.glassRaised)
              .onClick(() => this.onOpenTimer())
          }
          Text(this.modeLabel).fontSize(10).fontColor(this.colors.textMuted)
            .onClick(() => this.onMode())
        }.width('100%')
      }.width('100%').alignItems(HorizontalAlign.Start).margin({ top: this.compact ? 10 : 16 })
      Blank()
      if (this.playbackFailed) {
        Button('播放失败 · 点击重试').fontSize(11).height(30).padding({ left: 14, right: 14 })
          .fontColor(this.colors.onPrimary).backgroundColor(this.colors.primary).borderRadius(15)
          .margin({ bottom: 6 }).onClick(() => this.onRetry())
      }
      Row({ space: 4 }) {
        Button() {
          // Same solid glyph in both states: the state is the colour. Unfavorited
          // stays a dim grey, favorited takes the artwork-derived accent so it
          // never disappears against a monochrome theme.
          Image(this.favorite ? $r('app.media.ic_heart_filled') : $r('app.media.ic_heart'))
            .width(28).height(28).fillColor(this.favorite ? this.colors.tintAccent : this.colors.textMuted)
        }.width(44).height(44).backgroundColor(Color.Transparent)
          .enabled(!this.favoriteBusy).opacity(this.favoriteBusy ? 0.5 : 1)
          .accessibilityText(this.favorite ? '取消收藏' : '收藏歌曲')
          .onClick(() => this.onFavorite())
        Blank()
        this.control($r('app.media.ic_queue'), '播放队列', () => this.onQueue())
      }.width('100%').margin({ top: this.compact ? 4 : 8, bottom: 8 })
    }
    .width('100%').height('100%').padding({ left: 22, right: 22, bottom: this.bottomPadding })
  }
}
