import { HdsNavigation, HdsNavigationTitleMode, HdsNavDestination, HdsNavDestinationTitleMode, IconStyleMode } from '@kit.UIDesignKit';
import { Track } from '../model/Track';
import { Album } from '../model/Library';
import { MusicArtist, MusicPlaylist, PersonalRoute } from '../model/PersonalLibrary';
import { PersonalLibrarySource } from '../services/PersonalLibrarySource';
import { libraryTitleBar } from '../theme/LibraryNavigation';
import { ThemePalette, darkTheme } from '../theme/MusicTheme';
import { CoverArt } from './CoverArt';
import { PersonalBrowser } from './PersonalBrowser';

@Component
export struct MyLibrary {
  @StorageProp('palette') palette: ThemePalette = darkTheme;
  @StorageProp('playerBottomInsetPx') bottomInsetPx: number = 0;
  @Prop topInset: number = 0;
  @Prop connected: boolean = false;
  @Prop activeUsername: string = '';
  @Prop serverDescription: string = '';
  @Prop currentTrackId: string = '';
  @Prop starredAlbumIds: string[] = [];
  @Prop starredArtistIds: string[] = [];
  @Prop favoritePending: string[] = [];
  @Prop @Watch('accountChanged') accountKey: string = '';
  @Prop @Watch('contentChanged') revision: number = 0;
  source: PersonalLibrarySource | undefined = undefined;
  pageStack: NavPathStack = new NavPathStack();
  settingsScroller: Scroller = new Scroller();
  @BuilderParam settingsContent: () => void = this.emptySettings;
  onPlay: (track: Track, queue: Track[], index?: number) => void = () => {};
  onShufflePlay: (tracks: Track[]) => void = () => {};
  onToggleAlbumStar: (album: Album) => void = () => {};
  onToggleArtistStar: (artist: MusicArtist) => void = () => {};
  onTrackMore: (track: Track, onRemove?: () => void) => void = () => {};
  setBackHandler: (handler: () => boolean) => void = () => {};
  private homeScroller: Scroller = new Scroller();
  private playlistEpoch: number = 0;
  @State private playlists: MusicPlaylist[] = [];
  @State private playlistsLoading: boolean = false;
  @State private playlistsError: string = '';

  aboutToAppear(): void { this.setBackHandler(() => this.goBack()); this.loadPlaylists(); }
  aboutToDisappear(): void { ++this.playlistEpoch; this.setBackHandler(() => false); }
  private accountChanged(): void {
    ++this.playlistEpoch; this.playlists = []; this.playlistsError = '';
    this.pageStack.clear(false); this.loadPlaylists();
  }
  private contentChanged(): void { this.loadPlaylists(); }
  private goBack(): boolean {
    if (!this.pageStack.size()) { return false; }
    this.pageStack.pop(); return true;
  }
  private open(route: PersonalRoute): void { this.pageStack.pushPathByName('my-browser', route); }
  private settings(): void {
    const names = this.pageStack.getAllPathName();
    if (names[names.length - 1] !== 'my-settings') { this.pageStack.pushPathByName('my-settings', null); }
  }
  private async loadPlaylists(): Promise<void> {
    const source = this.source;
    const epoch = ++this.playlistEpoch;
    if (!source || !source.snapshot().connected) { this.playlists = []; this.playlistsLoading = false; return; }
    this.playlistsLoading = true; this.playlistsError = '';
    try { const items = await source.playlists(); if (epoch === this.playlistEpoch) { this.playlists = items; } }
    catch (_) { if (epoch === this.playlistEpoch) { this.playlistsError = '播放列表暂时未能加载'; } }
    finally { if (epoch === this.playlistEpoch) { this.playlistsLoading = false; } }
  }

  @Builder
  private sectionTitle(title: string) {
    Text(title).fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.palette.textTertiary).width('100%').padding({ left: 2, top: 3, bottom: 2 })
  }
  @Builder
  private menuRow(icon: Resource, title: string, subtitle: string, kind: string) {
    Row({ space: 14 }) {
      Stack() { Image(icon).width(23).height(23).fillColor(this.palette.accent) }.width(38).height(38).backgroundColor(this.palette.glassRaised).borderRadius(11)
      Column({ space: 4 }) {
        Text(title).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.palette.textPrimary)
        Text(subtitle).fontSize(10).fontColor(this.palette.textMuted).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      Image($r('app.media.ic_chevron_right')).width(14).height(14).fillColor(this.palette.textMuted).opacity(0.4)
    }.id('my-entry-' + kind).width('100%').padding({ left: 14, right: 16, top: 12, bottom: 12 })
      .onClick(() => this.open({ kind, title })).accessibilityText(title + '，' + subtitle)
  }
  @Builder
  private likedMusic() {
    Row({ space: 13 }) {
      Stack() { Image($r('app.media.ic_heart_filled')).width(23).height(23).fillColor(this.palette.onGradient) }.width(48).height(48).borderRadius(12)
        .linearGradient({ angle: 135, colors: [[this.palette.gradientStart, 0], [this.palette.gradientEnd, 1]] })
      Column({ space: 6 }) {
        Text('喜欢的音乐').fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.palette.textPrimary)
        Text('收藏的歌曲，随时重听').fontSize(11).fontColor(this.palette.textMuted)
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      Image($r('app.media.ic_chevron_right')).width(14).height(14).fillColor(this.palette.textMuted).opacity(0.4)
    }.id('my-liked-music').width('100%').padding(14).backgroundColor(this.palette.glassSurface).borderRadius(16)
      .onClick(() => this.open({ kind: 'favorites', title: '喜欢的音乐' }))
  }
  @Builder
  private connectionCard() {
    Row({ space: 12 }) {
      Stack() {
        Image($r('app.media.ic_server')).width(20).height(20).fillColor(this.connected ? this.palette.onPrimary : this.palette.accent)
      }.width(38).height(38).borderRadius(11).backgroundColor(this.connected ? this.palette.primary : this.palette.glassRaised)
      Column({ space: 3 }) {
        Text(this.connected ? (this.activeUsername || '已连接服务器') : '未连接 Navidrome')
          .fontSize(14).fontWeight(FontWeight.Medium).fontColor(this.palette.textPrimary).maxLines(1)
        Text(this.connected ? (this.serverDescription || '点击管理服务器与外观设置') : '前往设置连接你的音乐服务器')
          .fontSize(10).fontColor(this.palette.textMuted).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      Image($r('app.media.ic_chevron_right')).width(14).height(14).fillColor(this.palette.textMuted).opacity(0.4)
    }.width('100%').padding(14).backgroundColor(this.palette.glassSurface).borderRadius(16)
      .onClick(() => this.settings())
  }

  @Builder
  private home() {
    Scroll(this.homeScroller) {
      Column({ space: 18 }) {
        this.connectionCard()
        this.sectionTitle('资料库')
        Column() {
          this.menuRow($r('app.media.ic_artist'), '艺术家', '按艺术家浏览专辑', 'artists')
          this.menuRow($r('app.media.ic_music'), '歌曲', '搜索与播放所有歌曲', 'songs')
          this.menuRow($r('app.media.ic_album'), '专辑', '发现喜欢的整张作品', 'albums')
          this.menuRow($r('app.media.ic_genre'), '流派', '按音乐风格探索曲库', 'genres')
          this.menuRow($r('app.media.ic_heart_filled'), '收藏夹', '歌曲、专辑与艺术家', 'favorites')
          this.menuRow($r('app.media.ic_queue'), '播放列表', '整理属于你的听歌顺序', 'playlists')
        }.width('100%').backgroundColor(this.palette.glassSurface).borderRadius(17)
        Row() {
          Text('播放列表').fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.palette.textTertiary)
          Blank()
          if (this.playlistsLoading) { LoadingProgress().width(18).height(18).color(this.palette.accent).margin({ right: 12 }) }
          Button({ type: ButtonType.Circle }) { Image($r('app.media.ic_add')).width(17).height(17).fillColor(this.palette.onPrimary) }
            .id('my-new-playlist').width(30).height(30).backgroundColor(this.palette.primary).accessibilityText('新建播放列表')
            .onClick(() => this.open({ kind: 'playlists', title: '播放列表', startCreate: true }))
        }.width('100%')
        this.likedMusic()
        Column({ space: 10 }) {
          ForEach(this.playlists.slice(0, 6), (playlist: MusicPlaylist) => {
            Row({ space: 13 }) {
              CoverArt({ source: playlist.cover, edge: 44, radius: 11 })
              Column({ space: 4 }) {
                Text(playlist.name).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.palette.textPrimary).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
                Text(`${playlist.songCount} 首歌曲`).fontSize(10).fontColor(this.palette.textMuted)
              }.layoutWeight(1).alignItems(HorizontalAlign.Start)
              Image($r('app.media.ic_chevron_right')).width(14).height(14).fillColor(this.palette.textMuted).opacity(0.4)
            }.width('100%').padding({ left: 13, right: 16, top: 10, bottom: 10 })
              .backgroundColor(this.palette.glassSurface).borderRadius(14)
              .onClick(() => this.open({ kind: 'playlist-songs', title: playlist.name, playlist }))
          }, (playlist: MusicPlaylist) => playlist.id)
        }.width('100%')
        if (this.playlists.length > 6) { Text('查看全部播放列表').fontSize(12).fontColor(this.palette.accent).onClick(() => this.open({ kind: 'playlists', title: '播放列表' })) }
        if (this.playlistsError) {
          Row() { Text(this.playlistsError).fontSize(11).fontColor(this.palette.danger); Blank(); Text('重试').fontSize(11).fontColor(this.palette.accent).onClick(() => { this.source?.refresh(); this.loadPlaylists(); }) }.width('100%')
        }
        Row({ space: 12 }) {
          Image($r('app.media.ic_settings')).width(20).height(20).fillColor(this.palette.textTertiary)
          Text('设置').fontSize(14).fontColor(this.palette.textSecondary).layoutWeight(1)
          Text('服务器与账号').fontSize(10).fontColor(this.palette.textMuted)
          Image($r('app.media.ic_chevron_right')).width(14).height(14).fillColor(this.palette.textMuted).opacity(0.4)
        }.id('my-settings-entry').width('100%').padding({ top: 18, bottom: 8 }).onClick(() => this.settings())
      }.width('100%').padding({ left: 20, right: 20, top: this.topInset + 72, bottom: 88 + this.getUIContext().px2vp(this.bottomInsetPx) })
    }.id('my-home-scroll').width('100%').height(LayoutPolicy.matchParent).align(Alignment.TopStart).scrollBar(BarState.Off)
      .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP])
  }
  @Builder private emptySettings() { Column() {} }
  @Builder
  private pageMap(name: string, param: Object) {
    if (name === 'my-settings') {
      HdsNavDestination() { this.settingsContent() }.id('my-settings-page').titleMode(HdsNavDestinationTitleMode.MINI)
        .backgroundColor(this.palette.background)
        .titleBar(libraryTitleBar('设置', 'my-settings-title', this.palette, [], () => { this.goBack(); }))
        .bindToScrollable([this.settingsScroller]).onBackPressed(() => this.goBack())
    } else {
      PersonalBrowser({ route: param as PersonalRoute, accountKey: this.accountKey, revision: this.revision, source: this.source, topInset: this.topInset,
        currentTrackId: this.currentTrackId, starredAlbumIds: this.starredAlbumIds, starredArtistIds: this.starredArtistIds,
        favoritePending: this.favoritePending,
        onToggleAlbumStar: (album: Album) => this.onToggleAlbumStar(album),
        onToggleArtistStar: (artist: MusicArtist) => this.onToggleArtistStar(artist),
        onShufflePlay: (tracks: Track[]) => this.onShufflePlay(tracks),
        onTrackMore: (track: Track, onRemove?: () => void) => this.onTrackMore(track, onRemove),
        onNavigate: (route: PersonalRoute) => this.open(route), onBack: () => { this.goBack(); },
        onSettings: () => this.settings(), onPlay: (track: Track, queue: Track[], index?: number) => this.onPlay(track, queue, index) })
    }
  }
  build() {
    HdsNavigation(this.pageStack) {
      this.home()
    }.id('my-navigation').titleMode(HdsNavigationTitleMode.MINI).hideBackButton(true)
      .titleBar(libraryTitleBar('我的', 'personal-home-title', this.palette, [
        { content: { icon: $r('app.media.ic_refresh'), label: '刷新', type: IconStyleMode.SMALL,
          componentId: 'my-refresh-button', isEnabled: !this.playlistsLoading, action: () => { this.source?.refresh(); this.loadPlaylists(); } } },
        { content: { icon: $r('app.media.ic_settings'), label: '设置',
          type: IconStyleMode.SMALL, componentId: 'my-settings-button', action: () => this.settings() } }
      ]))
      .bindToScrollable([this.homeScroller]).mode(NavigationMode.Stack).navDestination(this.pageMap)
      .onNavBarStateChange((visible: boolean) => { if (visible) { this.loadPlaylists(); } })
      .width('100%').height('100%').backgroundColor(this.palette.background)
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP])
  }
}
