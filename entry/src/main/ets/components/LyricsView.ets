import { ThemePalette, darkTheme } from '../theme/MusicTheme';
import { LyricsDocument, LyricLine } from '../model/Lyrics';
import { activeLyricIndex } from '../utils/LyricsUtils';

@Component
export struct LyricsView {
  @StorageProp('palette') palette: ThemePalette = darkTheme;
  @Prop @Watch('documentChanged') lyrics: LyricsDocument | undefined = undefined;
  @Prop @Watch('positionChanged') playbackPosition: number = 0;
  @Prop loading: boolean = false;
  @Prop message: string = '';
  onSeek: (position: number) => void = () => {};
  onRetry: () => void = () => {};
  onSettings: () => void = () => {};
  @State private active: number = -1;
  @State private browsing: boolean = false;
  @State private fontSizeLevel: number = 1;
  @State private offsetMs: number = 0;
  @State private showTranslation: boolean = true;
  private manualUntil: number = 0;
  private scroller: Scroller = new Scroller();

  aboutToAppear(): void { this.positionChanged(); }
  private documentChanged(): void {
    this.manualUntil = 0; this.browsing = false; this.active = -1; this.offsetMs = 0; this.positionChanged();
  }
  private positionChanged(): void {
    const index = activeLyricIndex(this.lyrics, this.playbackPosition + this.offsetMs);
    const changed = index !== this.active;
    this.active = index;
    if (Date.now() < this.manualUntil) { return; }
    const resume = this.browsing;
    this.browsing = false;
    if (changed || resume) { this.follow(); }
  }
  private follow(): void {
    if (this.active < 0) { return; }
    try { this.scroller.scrollToIndex(this.active, true, ScrollAlign.CENTER); } catch (_) {}
  }
  private resumeFollow(): void { this.manualUntil = 0; this.browsing = false; this.follow(); }
  private activeFontSize(): number { return [19, 21, 24][this.fontSizeLevel] || 21; }
  private normalFontSize(): number { return [15, 17, 19][this.fontSizeLevel] || 17; }
  private transFontSize(): number { return [12, 13, 14][this.fontSizeLevel] || 13; }
  private hasTranslations(): boolean {
    return !!this.lyrics?.lines.some((line: LyricLine): boolean => !!line.translation);
  }
  private offsetLabel(): string {
    if (this.offsetMs === 0) { return '0.0s'; }
    const sec = (this.offsetMs / 1000).toFixed(1);
    return this.offsetMs > 0 ? '+' + sec + 's' : sec + 's';
  }
  private adjustOffset(deltaMs: number): void {
    this.offsetMs = Math.max(-10000, Math.min(10000, this.offsetMs + deltaMs));
    this.positionChanged();
  }

  build() {
    Column({ space: 10 }) {
      if (this.loading) {
        Blank()
        LoadingProgress().width(32).height(32).color(this.palette.accent)
        Text(this.message || '正在查找歌词…').fontSize(13).fontColor(this.palette.textSecondary)
        Blank()
      } else if (this.lyrics?.instrumental) {
        Blank()
        Text('纯音乐，无歌词').fontSize(19).fontColor(this.palette.textPrimary)
        Text('来源：' + this.lyrics.provider).fontSize(11).fontColor(this.palette.textMuted)
        Blank()
      } else if (this.lyrics && this.lyrics.lines.length) {
        Text('来源：' + this.lyrics.provider + (this.lyrics.synced ? ' · 同步歌词，可点击跳转' : ' · 纯文本歌词'))
          .fontSize(11).fontColor(this.palette.textTertiary).width('100%')
        List({ scroller: this.scroller }) {
          ForEach(this.lyrics.lines, (line: LyricLine, index: number) => {
            ListItem() {
              Column({ space: 4 }) {
                Text(line.text || '♪')
                  .fontSize(index === this.active ? this.activeFontSize() : this.normalFontSize())
                  .fontWeight(index === this.active ? FontWeight.Bold : FontWeight.Medium)
                  .fontColor(index === this.active ? this.palette.accent : this.palette.textSecondary)
                  .opacity(index === this.active || !this.lyrics?.synced ? 1 : 0.72)
                  .lineHeight(index === this.active ? this.activeFontSize() + 8 : this.normalFontSize() + 7)
                  .width('100%').textAlign(TextAlign.Center)
                  .animation({ duration: 180, curve: Curve.EaseOut })
                if (this.showTranslation && line.translation) {
                  Text(line.translation)
                    .fontSize(this.transFontSize())
                    .fontColor(index === this.active ? this.palette.textSecondary : this.palette.textMuted)
                    .width('100%').textAlign(TextAlign.Center)
                }
              }.width('100%').constraintSize({ minHeight: 48 }).padding({ left: 12, right: 12, top: 10, bottom: 10 })
                .onClick(() => {
                  if (this.lyrics?.synced && line.time >= 0) {
                    this.onSeek(Math.max(0, line.time - this.offsetMs));
                    this.resumeFollow();
                  }
                })
            }
          }, (line: LyricLine, index: number) => index + ':' + line.time)
        }.layoutWeight(1).width('100%').scrollBar(BarState.Off).contentStartOffset(96).contentEndOffset(136)
          .onAppear(() => this.follow())
          .onTouch((event: TouchEvent) => {
            if (event.type === TouchType.Down) { this.manualUntil = Date.now() + 4000; this.browsing = true; }
          })
        Row({ space: 6 }) {
          if (this.lyrics.synced) {
            Button('-0.5s').fontSize(10).height(28).padding({ left: 8, right: 8 })
              .backgroundColor(this.palette.surfaceRaised).fontColor(this.palette.textSecondary)
              .onClick(() => this.adjustOffset(-500))
            Button(this.offsetLabel()).fontSize(10).height(28).padding({ left: 8, right: 8 })
              .backgroundColor(this.offsetMs !== 0 ? this.palette.selectedSurface : this.palette.surfaceRaised)
              .fontColor(this.offsetMs !== 0 ? this.palette.accent : this.palette.textMuted)
              .onClick(() => { this.offsetMs = 0; this.positionChanged(); })
            Button('+0.5s').fontSize(10).height(28).padding({ left: 8, right: 8 })
              .backgroundColor(this.palette.surfaceRaised).fontColor(this.palette.textSecondary)
              .onClick(() => this.adjustOffset(500))
          }
          Button('字号').fontSize(10).height(28).padding({ left: 8, right: 8 })
            .backgroundColor(this.palette.surfaceRaised).fontColor(this.palette.textSecondary)
            .onClick(() => { this.fontSizeLevel = (this.fontSizeLevel + 1) % 3; })
          if (this.hasTranslations()) {
            Button('译').fontSize(10).height(28).padding({ left: 8, right: 8 })
              .backgroundColor(this.showTranslation ? this.palette.primary : this.palette.surfaceRaised)
              .fontColor(this.showTranslation ? this.palette.onPrimary : this.palette.textSecondary)
              .onClick(() => { this.showTranslation = !this.showTranslation; })
          }
          Blank()
          if (this.browsing && this.lyrics.synced) {
            Button('当前行').fontSize(10).height(28).padding({ left: 10, right: 10 })
              .backgroundColor(this.palette.surfaceRaised).fontColor(this.palette.accent).onClick(() => this.resumeFollow())
          }
          Button('重试').fontSize(10).height(28).padding({ left: 10, right: 10 })
            .backgroundColor(this.palette.surfaceRaised).fontColor(this.palette.textSecondary).onClick(() => this.onRetry())
        }.width('100%')
      } else {
        Blank()
        Text(this.message || '暂无匹配歌词，或来源暂时不可用').fontSize(14).fontColor(this.palette.textSecondary).textAlign(TextAlign.Center)
        Button('重试').fontSize(12).backgroundColor(this.palette.surfaceRaised).fontColor(this.palette.accent).onClick(() => this.onRetry())
        Button('设置歌词来源').fontSize(12).backgroundColor(Color.Transparent).fontColor(this.palette.textTertiary).onClick(() => this.onSettings())
        Blank()
      }
    }.width('100%').layoutWeight(1)
  }
}
