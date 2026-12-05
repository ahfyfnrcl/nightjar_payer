import { ThemePalette, darkTheme } from '../theme/MusicTheme';
import { listeningStats } from '../services/ListeningStatsStore';
import { ListeningSummary, TopStatItem, summarize } from '../utils/ListeningStats';

const CHART_HEIGHT = 112;
const BASELINE = 92;
const TOP_PAD = 6;
const WEEKDAYS = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];

// Canvas is overkill for one polyline; Path commands are declarative and follow
// the palette. Shape coordinates are in px, so geometry is converted once from
// the measured vp width.
function tint(hex: string, alpha: number): string {
  const value = hex.indexOf('#') === 0 ? hex.substring(1) : hex;
  const rgb = value.length === 8 ? value.substring(2) : value;
  let alphaHex = Math.round(Math.max(0, Math.min(1, alpha)) * 255).toString(16);
  if (alphaHex.length < 2) { alphaHex = '0' + alphaHex; }
  return '#' + alphaHex + rgb;
}

@Component
export struct ListeningStatsSection {
  @StorageProp('palette') palette: ThemePalette = darkTheme;
  @StorageProp('listeningStatsRevision') @Watch('recompute') revision: number = 0;
  @State @Watch('onWindowChanged') private windowDays: number = 7;
  @State private chartWidth: number = 0;
  @State private selectedDay: number = -1;
  @State private stats: ListeningSummary = summarize(listeningStats.snapshot(), Date.now(), 7);
  private computedAt: number = Date.now();

  aboutToAppear(): void {
    this.recompute();
  }

  private onWindowChanged(): void {
    this.selectedDay = -1;
    this.recompute();
  }

  private recompute(): void {
    const now = Date.now();
    this.computedAt = now;
    this.stats = summarize(listeningStats.snapshot(), now, this.windowDays);
  }

  private chartPeak(summary: ListeningSummary): number {
    const currentPeak = this.peak(summary.current);
    const previousPeak = this.windowDays === 7 ? this.peak(summary.previous) : 1;
    return Math.max(currentPeak, previousPeak);
  }

  private peak(values: number[]): number {
    let peak = 1;
    for (let i = 0; i < values.length; i++) { if (values[i] > peak) { peak = values[i]; } }
    return peak;
  }

  private plotWidth(): number {
    return this.chartWidth > 0 ? this.getUIContext().vp2px(this.chartWidth) : 0;
  }

  private pointX(index: number, count: number): number {
    if (count <= 1 || this.chartWidth <= 0) { return 0; }
    return this.getUIContext().vp2px(this.chartWidth * index / (count - 1));
  }

  private pointY(value: number, peak: number): number {
    const baseline = this.getUIContext().vp2px(BASELINE);
    const top = this.getUIContext().vp2px(TOP_PAD);
    return baseline - (value / peak) * (baseline - top);
  }

  private linePath(values: number[], peak: number): string {
    let path = '';
    for (let i = 0; i < values.length; i++) {
      path += (i === 0 ? 'M' : 'L') + this.pointX(i, values.length).toFixed(1) + ' ' +
        this.pointY(values[i], peak).toFixed(1);
    }
    return path;
  }

  private areaPath(values: number[], peak: number): string {
    if (!values.length) { return ''; }
    const baseline = this.getUIContext().vp2px(BASELINE).toFixed(1);
    // Start on the baseline, trace the line (its leading "M" becomes "L"), then close.
    return 'M0 ' + baseline + ' L' + this.linePath(values, peak).substring(1) +
      'L' + this.plotWidth().toFixed(1) + ' ' + baseline + 'Z';
  }

  private gridPath(): string {
    const width = this.plotWidth();
    const baseline = this.getUIContext().vp2px(BASELINE);
    return 'M0 0 L' + width + ' 0 M0 ' + (baseline / 2) + ' L' + width + ' ' + (baseline / 2) +
      ' M0 ' + baseline + ' L' + width + ' ' + baseline;
  }

  private labelX(index: number, count: number): number {
    if (count <= 1) { return this.chartWidth / 2; }
    return this.chartWidth * index / (count - 1);
  }

  private labelText(index: number, count: number): string {
    const date = new Date(this.computedAt - (count - 1 - index) * 86400000);
    return String(date.getMonth() + 1) + '.' + String(date.getDate());
  }

  private showLabel(index: number, count: number): boolean {
    return count <= 7 || index === count - 1 || index % 7 === 0;
  }

  private hoursText(minutes: number): string {
    if (minutes <= 0) { return '0 小时'; }
    if (minutes < 60) { return String(minutes) + ' 分钟'; }
    return (Math.round(minutes / 6) / 10).toFixed(1) + ' 小时';
  }

  private insight(summary: ListeningSummary): string {
    if (summary.empty) { return '播放几首歌后，这里会显示你的听歌习惯'; }
    const hour = summary.busiestHour < 0 ? 0 : summary.busiestHour;
    const weekday = summary.busiestWeekday < 0 ? '' : WEEKDAYS[summary.busiestWeekday];
    const days = this.windowDays === 7 ? '这 7 天' : '这 30 天';
    return days + '最常在 ' + String(hour) + '-' + String(hour + 2) + ' 点听，' + weekday + '听得最多';
  }

  @Builder
  private windowPicker() {
    Row() {
      Text('7 天').fontSize(11).fontWeight(this.windowDays === 7 ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(this.windowDays === 7 ? this.palette.textPrimary : this.palette.textMuted)
        .padding({ left: 11, right: 11, top: 4, bottom: 4 }).borderRadius(11)
        .backgroundColor(this.windowDays === 7 ? this.palette.surfaceRaised : Color.Transparent)
        .onClick(() => { this.windowDays = 7; })
        .accessibilityText('查看最近 7 天统计')
      Text('30 天').fontSize(11).fontWeight(this.windowDays === 30 ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(this.windowDays === 30 ? this.palette.textPrimary : this.palette.textMuted)
        .padding({ left: 11, right: 11, top: 4, bottom: 4 }).borderRadius(11)
        .backgroundColor(this.windowDays === 30 ? this.palette.surfaceRaised : Color.Transparent)
        .onClick(() => { this.windowDays = 30; })
        .accessibilityText('查看最近 30 天统计')
    }
  }

  @Builder
  private legend(color: string, label: string) {
    Row({ space: 4 }) {
      Circle({ width: 5, height: 5 }).fill(color)
      Text(label).fontSize(10).fontColor(this.palette.textTertiary)
    }
  }

  @Builder
  private metric(icon: Resource, label: string, value: string) {
    Column({ space: 3 }) {
      Row({ space: 4 }) {
        Image(icon).width(10).height(10).fillColor(this.palette.textMuted)
        Text(label).fontSize(10).fontColor(this.palette.textMuted).maxLines(1)
      }
      Text(value).fontSize(18).fontWeight(FontWeight.Medium).fontColor(this.palette.textPrimary)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
    }.layoutWeight(1).alignItems(HorizontalAlign.Start)
  }

  private selectChartPoint(x: number, count: number): void {
    if (this.chartWidth <= 0 || count <= 1) {
      this.selectedDay = count === 1 ? 0 : -1;
      return;
    }
    const index = Math.round(Math.max(0, Math.min(1, x / this.chartWidth)) * (count - 1));
    this.selectedDay = this.selectedDay === index ? -1 : index;
  }

  @Builder
  private topRow(title: string, items: TopStatItem[]) {
    if (items.length) {
      Column({ space: 6 }) {
        Text(title).fontSize(11).fontColor(this.palette.textTertiary).width('100%')
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(items, (item: TopStatItem) => {
            Text(`${item.name} · ${item.count} 次`)
              .fontSize(10).fontColor(this.palette.textSecondary)
              .padding({ left: 10, right: 10, top: 5, bottom: 5 })
              .backgroundColor(this.palette.surfaceRaised).borderRadius(12)
              .margin({ right: 6, bottom: 6 }).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          }, (item: TopStatItem) => item.name)
        }.width('100%')
      }.width('100%').alignItems(HorizontalAlign.Start)
    }
  }

  build() {
    Column({ space: 12 }) {
      Row({ space: 8 }) {
        Column({ space: 3 }) {
          Text('听歌统计').fontSize(20).fontWeight(FontWeight.Bold).fontColor(this.palette.textPrimary)
          Text('每日播放首数 · 本机记录').fontSize(10).fontColor(this.palette.textTertiary)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        this.windowPicker()
      }.width('100%')
      Column({ space: 4 }) {
        Row({ space: 10 }) {
          Text(this.selectedDay >= 0 && this.selectedDay < this.stats.current.length ?
            `${this.labelText(this.selectedDay, this.stats.current.length)} · ${this.stats.current[this.selectedDay]} 首` :
            `峰值 ${this.chartPeak(this.stats)} 首`)
            .fontSize(10).fontColor(this.selectedDay >= 0 ? this.palette.accent : this.palette.textMuted)
          Blank()
          this.legend(this.palette.accent, '本周期')
          if (this.windowDays === 7) { this.legend(this.palette.textMuted, '上一周期') }
        }.width('100%')
        Stack({ alignContent: Alignment.TopStart }) {
          Path().commands(this.gridPath()).width('100%').height(CHART_HEIGHT)
            .stroke(this.palette.divider).strokeWidth(0.5).fill(Color.Transparent)
          if (this.windowDays === 7) {
            Path().commands(this.linePath(this.stats.previous, this.chartPeak(this.stats)))
              .width('100%').height(CHART_HEIGHT).stroke(tint(this.palette.textMuted, 0.55))
              .strokeWidth(1).strokeDashArray([3, 3]).fill(Color.Transparent)
          }
          Path().commands(this.areaPath(this.stats.current, this.chartPeak(this.stats)))
            .width('100%').height(CHART_HEIGHT).fill(tint(this.palette.accent, 0.14)).strokeWidth(0)
          Path().commands(this.linePath(this.stats.current, this.chartPeak(this.stats)))
            .width('100%').height(CHART_HEIGHT).stroke(this.palette.accent).strokeWidth(2).fill(Color.Transparent)
          if (this.selectedDay >= 0 && this.selectedDay < this.stats.current.length && this.chartWidth > 0) {
            Circle({ width: 8, height: 8 }).fill(this.palette.accent)
              .position({
                x: this.labelX(this.selectedDay, this.stats.current.length) - 4,
                y: this.getUIContext().px2vp(this.pointY(this.stats.current[this.selectedDay], this.chartPeak(this.stats))) - 4
              })
          }
        }
        .width('100%').height(CHART_HEIGHT)
        .onAreaChange((_old: Area, next: Area) => { this.chartWidth = Number(next.width); })
        .onClick((event: ClickEvent) => { this.selectChartPoint(event.x, this.stats.current.length); })
        Stack() {
          ForEach(this.stats.current, (_value: number, index: number) => {
            if (this.showLabel(index, this.stats.current.length)) {
              Text(this.labelText(index, this.stats.current.length)).fontSize(9)
                .fontColor(this.selectedDay === index ? this.palette.accent : this.palette.textMuted)
                .width(32).textAlign(TextAlign.Center)
                .position({ x: Math.max(0, Math.min(this.chartWidth - 32, this.labelX(index, this.stats.current.length) - 16)), y: 0 })
            }
          }, (_value: number, index: number) => String(index))
        }.width('100%').height(14)
      }.width('100%')
      Column({ space: 10 }) {
        Row({ space: 10 }) {
          this.metric($r('app.media.ic_play'), '播放', String(this.stats.plays) + ' 首')
          this.metric($r('app.media.ic_timer'), '时长', this.hoursText(this.stats.minutes))
          this.metric($r('app.media.ic_artist'), '歌手', String(this.stats.artists) + ' 位')
        }.width('100%')
        Row({ space: 10 }) {
          this.metric($r('app.media.ic_album'), '专辑', String(this.stats.albums) + ' 张')
          this.metric($r('app.media.ic_heart'), '新收藏', String(this.stats.favorites) + ' 首')
          this.metric($r('app.media.ic_repeat'), '连续', String(this.stats.streak) + ' 天')
        }.width('100%')
      }.width('100%')
      this.topRow('常听歌手', this.stats.topArtists)
      this.topRow('常听专辑', this.stats.topAlbums)
      Text(this.insight(this.stats)).fontSize(11).fontColor(this.palette.textSecondary).width('100%').maxLines(2)
    }.width('100%').margin({ top: 26 })
  }
}
