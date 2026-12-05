import { HdsNavigation, HdsNavDestination, HdsNavigationTitleMode, HdsNavDestinationTitleMode, TextStyleMode, IconStyleMode, HdsNavigationMenuItemOptions } from '@kit.UIDesignKit';
import { libraryTitleBar } from '../theme/LibraryNavigation';
import { Track } from '../model/Track';
import { Album } from '../model/Library';
import { formatTime } from '../utils/MusicUtils';
import { ThemePalette, darkTheme } from '../theme/MusicTheme';
import { SubsonicFailure } from '../services/NavidromeClient';
import { CoverArt } from './CoverArt';
import { AlbumDetailView } from './AlbumDetailView';
import { ListeningStatsSection } from './ListeningStatsSection';

interface AlbumShelfRouteParam {
  kind: string;
  title: string;
}

interface FeaturedItem {
  id: string;
  title: string;
  artist: string;
  cover: string;
  duration: number;
  year: number;
  track?: Track;
  album?: Album;
}

@Component
struct AlbumShelf {
  @StorageProp('palette') palette: ThemePalette = darkTheme;
  @Prop title: string = '';
  @Prop albums: Album[] = [];
  @Prop revision: number = 0;
  @Prop loading: boolean = false;
  @Prop emptyText: string = '暂无专辑';
  onOpen: (album: Album) => void = () => {};
  onMore: () => void = () => {};

  // Two explicit rows (top half then bottom half) instead of a multi-lane list:
  // a horizontal List with lanes fills column-major, which would interleave the
  // albums. Two rows inside one horizontal Scroll keep natural reading order and
  // scroll together with a swipe.
  private topAlbums(): Album[] { return this.albums.slice(0, Math.ceil(this.albums.length / 2)); }
  private bottomAlbums(): Album[] { return this.albums.slice(Math.ceil(this.albums.length / 2)); }

  build() {
    Column({ space: 14 }) {
      Row({ space: 6 }) {
        Text(this.title).fontSize(20).fontWeight(FontWeight.Bold).fontColor(this.palette.textPrimary)
        Blank()
        Text('查看更多').fontSize(11).fontColor(this.palette.accent).onClick(() => this.onMore())
      }.width('100%')
      if (this.albums.length) {
        Scroll() {
          Column({ space: 12 }) {
            Row({ space: 12 }) {
              ForEach(this.topAlbums(), (album: Album) => {
                Column({ space: 5 }) {
                  CoverArt({ source: album.cover, edge: 92, radius: 7 })
                  Text(album.title).fontSize(12).fontWeight(FontWeight.Medium).fontColor(this.palette.textPrimary)
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
                  Text(album.artist).fontSize(10).fontColor(this.palette.textTertiary).maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
                }.width(92).alignItems(HorizontalAlign.Start).onClick(() => this.onOpen(album))
                  .accessibilityText('打开专辑 ' + album.title + '，' + album.artist)
              }, (album: Album) => album.id + ':top:' + this.revision)
            }
            Row({ space: 12 }) {
              ForEach(this.bottomAlbums(), (album: Album) => {
                Column({ space: 5 }) {
                  CoverArt({ source: album.cover, edge: 92, radius: 7 })
                  Text(album.title).fontSize(12).fontWeight(FontWeight.Medium).fontColor(this.palette.textPrimary)
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
                  Text(album.artist).fontSize(10).fontColor(this.palette.textTertiary).maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
                }.width(92).alignItems(HorizontalAlign.Start).onClick(() => this.onOpen(album))
                  .accessibilityText('打开专辑 ' + album.title + '，' + album.artist)
              }, (album: Album) => album.id + ':bottom:' + this.revision)
            }
          }.alignItems(HorizontalAlign.Start)
        }.width('100%').height(288).scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off)
      } else if (this.loading) {
        Row({ space: 12 }) {
          ForEach([0, 1, 2, 3], (slot: number) => {
            Column({ space: 6 }) {
              Column().width(92).height(92).borderRadius(7).backgroundColor(this.palette.surfaceRaised)
              Column().width(76).height(11).borderRadius(4).backgroundColor(this.palette.surfaceRaised)
              Column().width(54).height(9).borderRadius(4).backgroundColor(this.palette.surfaceRaised)
            }.width(92).alignItems(HorizontalAlign.Start)
          }, (slot: number) => String(slot))
        }.width('100%').height(136)
      } else {
        Text(this.emptyText).fontSize(12).fontColor(this.palette.placeholder).width('100%')
          .padding({ top: 15, bottom: 25 })
      }
    }.width('100%').margin({ top: 24 })
  }
}

@Component
export struct LibraryHome {
  @StorageProp('palette') palette: ThemePalette = darkTheme;
  @StorageProp('playerBottomInsetPx') bottomInsetPx: number = 0;
  @Prop connected: boolean = false;
  @Prop busy: boolean = false;
  @Prop songsLoading: boolean = false;
  @Prop topInset: number = 0;
  @Prop currentTrackId: string = '';
  @Prop starredAlbumIds: string[] = [];
  @Prop favoritePending: string[] = [];
  @Prop @Watch('reload') revision: number = 0;
  @Prop @Watch('accountChanged') accountKey: string = '';
  loadAlbums: (kind: string, offset: number, size: number) => Promise<Album[]> = async () => [];
  loadAlbum: (album: Album) => Promise<Track[]> = async () => [];
  loadFeatured: () => Promise<Track[]> = async () => [];
  onPlay: (track: Track, queue: Track[], index?: number) => void = () => {};
  onShufflePlay: (tracks: Track[]) => void = () => {};
  onToggleAlbumStar: (album: Album) => void = () => {};
  onTrackMore: (track: Track) => void = () => {};
  onConnect: () => void = () => {};
  onSongs: () => void = () => {};
  onSearch: () => void = () => {};
  onRefreshSongs: () => void = () => {};
  onAuthExpired: () => void = () => {};
  setBackHandler: (handler: () => boolean) => void = () => {};
  @State private loading: boolean = false;
  @State private warning: string = '';
  @State private recent: Album[] = [];
  @State private frequent: Album[] = [];
  @State private newest: Album[] = [];
  @State private featured: FeaturedItem[] = [];
  @State private featuredTracks: Track[] = [];
  @State private renderVersion: number = 0;
  @State private detail: Album | undefined = undefined;
  @State private tracks: Track[] = [];
  @State private detailLoading: boolean = false;
  @State private shelfKind: string = '';
  @State private shelfTitle: string = '';
  @State private browseAlbums: Album[] = [];
  @State private browseLoading: boolean = false;
  @State private moreAvailable: boolean = false;
  @State private viewWidth: number = 365;
  private homeScroller: Scroller = new Scroller();
  private albumScroller: Scroller = new Scroller();
  private shelfScroller: Scroller = new Scroller();
  songsScroller: Scroller = new Scroller();
  searchScroller: Scroller = new Scroller();
  private remoteOffset: number = 0;
  private epoch: number = 0;
  private detailEpoch: number = 0;
  pageStack: NavPathStack = new NavPathStack();
  @BuilderParam songsContent: () => void = this.emptySongsContent;
  @BuilderParam searchContent: () => void = this.emptySongsContent;

  aboutToAppear(): void { this.setBackHandler(() => this.handleBack()); this.reload(); }
  aboutToDisappear(): void { ++this.epoch; ++this.detailEpoch; this.setBackHandler(() => false); }

  private handleBack(): boolean {
    if (this.pageStack.size() <= 0) { return false; }
    const pages = this.pageStack.getAllPathName();
    const leaving = pages[pages.length - 1];
    this.pageStack.pop();
    if (leaving === 'album-detail' || leaving === 'album-shelf') {
      ++this.detailEpoch;
      // Keep the outgoing album's render data until the native pop finishes.
      if (leaving === 'album-shelf') { this.shelfKind = ''; }
      this.warning = '';
    }
    return true;
  }

  private accountChanged(): void {
    this.recent = []; this.frequent = []; this.newest = []; this.featured = [];
    this.pageStack.clear(false);
    this.detail = undefined;
    this.shelfKind = '';
    this.tracks = [];
    ++this.detailEpoch;
    this.reload();
  }

  private reload(): void { this.fetchHome(); }

  private async safeAlbums(kind: string, epoch: number): Promise<Album[]> {
    try { return await this.loadAlbums(kind, 0, 16); }
    catch (error) {
      if (epoch === this.epoch) {
        this.warning = '部分曲库数据未能加载，已保留可用数据，请点击刷新重试。';
        if (error instanceof SubsonicFailure && (error.code === 40 || error.code === 41)) { this.onAuthExpired(); }
      }
      return [];
    }
  }

  private async safeFeatured(): Promise<Track[]> {
    try { return await this.loadFeatured(); } catch (_) { return []; }
  }

  private async fetchHome(): Promise<void> {
    const epoch = ++this.epoch;
    this.loading = true;
    this.warning = '';
    const remote = this.connected;
    let sections: Album[][] = [[], [], []];
    let featured: Track[] = [];
    if (remote) {
      const featuredRequest = this.safeFeatured();
      sections = await Promise.all([this.safeAlbums('recent', epoch), this.safeAlbums('frequent', epoch), this.safeAlbums('newest', epoch)]);
      featured = await featuredRequest;
    }
    if (epoch !== this.epoch) { return; }
    this.recent = sections[0];
    this.frequent = sections[1];
    this.newest = sections[2];
    this.featuredTracks = featured;
    this.featured = this.featuredTracks.map((track: Track): FeaturedItem => {
      return { id: track.id, title: track.title, artist: track.artist, cover: track.cover,
        duration: track.duration, year: track.year || 0, track, album: this.albumForTrack(track) };
    });
    if (!this.featured.length) {
      this.featured = this.newest.slice(0, 10).map((album: Album): FeaturedItem => {
        return { id: album.id, title: album.title, artist: album.artist, cover: album.cover,
          duration: album.duration, year: album.year, album };
      });
    }
    this.renderVersion++;
    this.loading = false;
  }

  private albumForTrack(track: Track): Album | undefined {
    if (!track.albumId) { return undefined; }
    return { id: 'album:' + track.albumId, remoteId: track.albumId, title: track.album,
      artist: track.artist, cover: track.cover, duration: track.duration, songCount: 0, year: track.year || 0 };
  }

  private async openAlbum(album: Album): Promise<void> {
    const epoch = ++this.detailEpoch;
    this.detail = album;
    this.tracks = [];
    this.detailLoading = true;
    this.warning = '';
    const pages = this.pageStack.getAllPathName();
    if (pages[pages.length - 1] !== 'album-detail') { this.pageStack.pushPathByName('album-detail', album); }
    try {
      const tracks = await this.loadAlbum(album);
      if (epoch !== this.detailEpoch) { return; }
      this.tracks = tracks;
      if (!tracks.length) { this.warning = '这张专辑暂时没有可播放的歌曲'; }
    } catch (_) {
      if (epoch === this.detailEpoch) { this.warning = '专辑加载失败，请检查连接后重试'; }
    } finally {
      if (epoch === this.detailEpoch) { this.detailLoading = false; }
    }
  }

  // Theme switching rebuilds the tab subtree, so a destination can outlive the
  // data it was opened with. Restore it from the route param when it is shown.
  private async restoreAlbum(album: Album): Promise<void> {
    const epoch = ++this.detailEpoch;
    this.detail = album;
    this.tracks = [];
    this.detailLoading = true;
    this.warning = '';
    try {
      const tracks = await this.loadAlbum(album);
      if (epoch !== this.detailEpoch) { return; }
      this.tracks = tracks;
      if (!tracks.length) { this.warning = '这张专辑暂时没有可播放的歌曲'; }
    } catch (_) {
      if (epoch === this.detailEpoch) { this.warning = '专辑加载失败，请检查连接后重试'; }
    } finally {
      if (epoch === this.detailEpoch) { this.detailLoading = false; }
    }
  }

  private async restoreShelf(route: AlbumShelfRouteParam): Promise<void> {
    const epoch = ++this.detailEpoch;
    this.shelfKind = route.kind;
    this.shelfTitle = route.title;
    this.browseAlbums = [];
    this.remoteOffset = 0;
    this.moreAvailable = false;
    this.warning = '';
    this.browseLoading = true;
    try {
      const albums = await this.loadAlbums(route.kind, 0, 24);
      if (epoch !== this.detailEpoch) { return; }
      this.browseAlbums = albums;
      this.remoteOffset = albums.length;
      this.moreAvailable = albums.length === 24;
    } catch (_) {
      if (epoch === this.detailEpoch) { this.warning = '专辑列表加载失败，请重试'; }
    } finally {
      if (epoch === this.detailEpoch) { this.browseLoading = false; }
    }
  }

  private async openMore(kind: string, title: string): Promise<void> {
    this.shelfKind = kind;
    this.shelfTitle = title;
    this.browseAlbums = [];
    this.remoteOffset = 0;
    this.moreAvailable = false;
    this.warning = '';
    this.browseLoading = true;
    const routeParam: AlbumShelfRouteParam = { kind, title };
    this.pageStack.pushPathByName('album-shelf', routeParam);
    const epoch = ++this.detailEpoch;
    try {
      const remote = this.connected ? await this.loadAlbums(kind, 0, 24) : [];
      if (epoch !== this.detailEpoch) { return; }
      this.browseAlbums = remote;
      this.remoteOffset = remote.length;
      this.moreAvailable = remote.length === 24;
    } catch (_) { if (epoch === this.detailEpoch) { this.warning = '专辑列表加载失败，请重试'; } }
    finally { if (epoch === this.detailEpoch) { this.browseLoading = false; } }
  }

  private async more(): Promise<void> {
    if (this.browseLoading || !this.moreAvailable) { return; }
    this.browseLoading = true;
    const epoch = this.detailEpoch;
    try {
      const albums = await this.loadAlbums(this.shelfKind, this.remoteOffset, 24);
      if (epoch !== this.detailEpoch) { return; }
      this.remoteOffset += albums.length;
      this.browseAlbums = this.browseAlbums.concat(albums.filter((album: Album) =>
        !this.browseAlbums.some((existing: Album) => existing.id === album.id)));
      this.moreAvailable = albums.length === 24;
    } catch (_) { if (epoch === this.detailEpoch) { this.warning = '加载更多失败，请稍后重试'; } }
    finally { if (epoch === this.detailEpoch) { this.browseLoading = false; } }
  }

  private cardSize(): number { return Math.max(78, Math.min(140, (this.viewWidth - 64) / 3)); }

  private heroHeight(): number { return this.topInset + 284; }

  @Builder
  private hero(item: FeaturedItem) {
    Stack() {
      if (item.cover) {
        Image(item.cover).width('100%').height('100%').objectFit(ImageFit.Cover).blur(28).opacity(0.55)
      }
      Column().width('100%').height('100%')
        .linearGradient({ angle: 180, colors: [[this.palette.heroScrimTop, 0], [this.palette.heroScrimMid, 0.4], [this.palette.background, 1]] })
      Row({ space: 16 }) {
        CoverArt({ source: item.cover, edge: 132, radius: 9 })
        Column({ space: 8 }) {
          Text('从你的曲库发现').fontSize(10).fontColor(this.palette.textSecondary)
          Text(item.title).fontSize(23).fontWeight(FontWeight.Bold).fontColor(this.palette.textPrimary)
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
          Text(item.artist).fontSize(12).fontColor(this.palette.textTertiary).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
          Row({ space: 6 }) {
            if (item.year > 0) {
              Text(item.year.toString()).fontSize(10).fontColor(this.palette.onPrimary).height(32)
                .padding({ left: 8, right: 8 }).backgroundColor(this.palette.primary).borderRadius(16)
            }
            Text(formatTime(item.duration)).fontSize(10).fontColor(this.palette.onPrimary).height(32)
              .padding({ left: 8, right: 8 }).backgroundColor(this.palette.primary).borderRadius(16)
            Button({ type: ButtonType.Circle }) {
              Image($r('app.media.ic_play')).width(16).height(16).fillColor(this.palette.onPrimary)
            }.id('featured-play').width(32).height(32).padding(0).borderRadius(16)
              .backgroundColor(this.palette.primary).accessibilityText('播放 ' + item.title)
              .onClick(() => {
                if (item.track) { this.onPlay(item.track, this.featuredTracks, this.featuredTracks.indexOf(item.track)); }
                else if (item.album) { this.openAlbum(item.album); }
              })
          }.id('featured-actions').height(32).alignItems(VerticalAlign.Center)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      }.width('100%').height('100%')
        .padding({ left: 20, right: 20, top: this.topInset + 76, bottom: 24 })
    }.height(this.heroHeight()).width('100%').clip(true)
      .onClick(() => {
        if (item.album) { this.openAlbum(item.album); }
        else if (item.track) { this.onPlay(item.track, this.featuredTracks, this.featuredTracks.indexOf(item.track)); }
      })
      .accessibilityText((item.album ? '打开专辑 ' : '播放歌曲 ') + item.title + '，' + item.artist)
  }

  // A saved session is being resumed: the library has no data yet, but offering
  // "连接 Navidrome" here would flash a login prompt before the restore lands.
  private waitingForSession(): boolean { return this.busy && !this.connected; }

  private setupTitle(): string {
    if (this.waitingForSession()) { return '正在恢复你的音乐库…'; }
    if (this.connected) { return this.loading ? '正在加载音乐库…' : 'Navidrome 暂时没有专辑'; }
    return '把你的音乐，放在一起';
  }

  private setupBody(): string {
    if (this.waitingForSession()) { return '正在读取已保存的登录…'; }
    if (this.connected) { return this.loading ? '正在从服务器读取专辑…' : '服务器有新内容后会出现在这里。'; }
    return '连接 Navidrome 后开始在线听歌。';
  }

  private shelfEmptyText(text: string): string { return this.loading || this.waitingForSession() ? '正在加载…' : text; }

  @Builder
  private setupCard() {
    Column({ space: 10 }) {
      Text(this.setupTitle()).fontSize(23).fontWeight(FontWeight.Bold).fontColor(this.palette.textPrimary)
      Text(this.setupBody())
        .fontSize(12).fontColor(this.palette.textTertiary).lineHeight(20)
      if (!this.connected && !this.waitingForSession()) {
        Button('连接 Navidrome').fontSize(11).fontColor(this.palette.onPrimary).backgroundColor(this.palette.primary).onClick(() => this.onConnect())
      }
    }.alignItems(HorizontalAlign.Start).width('100%').padding(22).borderRadius(14).backgroundColor(this.palette.surface)
  }

  @Builder
  private home() {
    Scroll(this.homeScroller) {
      Column() {
        // Artwork starts at window y=0. Only the overlaid controls avoid the
        // status bar/cutout; there is no separate opaque header above the hero.
        Stack({ alignContent: Alignment.Top }) {
          if (this.featured.length) {
            Swiper() {
              ForEach(this.featured, (item: FeaturedItem) => { this.hero(item) }, (item: FeaturedItem) => item.id + ':' + this.renderVersion)
            }.width('100%').height(this.heroHeight())
              .indicator(this.featured.length > 1 ? new DotIndicator().color(this.palette.divider).selectedColor(this.palette.accent).itemWidth(5).itemHeight(5).selectedItemWidth(12).selectedItemHeight(5) : false)
              .loop(true).autoPlay(true).interval(10000)
          } else {
            Column().width('100%').height('100%')
              .linearGradient({ angle: 180, colors: [[this.palette.gradientEnd, 0], [this.palette.background, 1]] })
            Column() { this.setupCard() }.width('100%')
              .padding({ left: 20, right: 20, top: this.topInset + 76, bottom: 16 })
          }
        }.id('library-immersive-hero').width('100%').height(this.heroHeight())
        if (this.warning) { Text(this.warning).fontSize(11).fontColor(this.palette.warning).padding(20).width('100%') }
        Column() {
          AlbumShelf({ title: '最近播放', albums: this.recent, revision: this.renderVersion, loading: this.loading || this.waitingForSession(),
            emptyText: this.shelfEmptyText('服务器还没有最近播放记录，先听一首喜欢的歌。'),
            onOpen: (album: Album): void => { this.openAlbum(album); }, onMore: (): void => { this.openMore('recent', '最近播放'); } })
          AlbumShelf({ title: '最常播放', albums: this.frequent, revision: this.renderVersion, loading: this.loading || this.waitingForSession(),
            emptyText: this.shelfEmptyText('听歌后，你常听的专辑会出现在这里。'),
            onOpen: (album: Album): void => { this.openAlbum(album); }, onMore: (): void => { this.openMore('frequent', '最常播放'); } })
          AlbumShelf({ title: '最近添加', albums: this.newest, revision: this.renderVersion, loading: this.loading || this.waitingForSession(),
            emptyText: this.shelfEmptyText('暂无专辑，服务器有新内容后会出现在这里。'),
            onOpen: (album: Album): void => { this.openAlbum(album); }, onMore: (): void => { this.openMore('newest', '最近添加'); } })
          ListeningStatsSection()
        }.padding({ left: 20, right: 20 }).width('100%')
      }.width('100%').padding({ bottom: 84 + this.getUIContext().px2vp(this.bottomInsetPx) })
    }.id('library-home-scroll').width('100%').height(LayoutPolicy.matchParent).align(Alignment.TopStart).scrollBar(BarState.Off)
      // Expand only the scrolling content, not the title/menu foreground.
      // matchParent expands size as well as position; 100% leaves a bottom gap.
      .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP])
  }

  @Builder
  private albumDetail() {
    AlbumDetailView({ album: this.detail, tracks: this.tracks, loading: this.detailLoading,
      warning: this.warning, topInset: this.topInset, currentTrackId: this.currentTrackId,
      starred: !!this.detail && this.starredAlbumIds.includes(this.detail.id),
      starBusy: !!this.detail && this.favoritePending.includes(this.detail.id),
      scroller: this.albumScroller,
      onPlay: (track: Track, queue: Track[], index?: number) => this.onPlay(track, queue, index),
      onShufflePlay: () => this.onShufflePlay(this.tracks),
      onToggleStar: () => { if (this.detail) { this.onToggleAlbumStar(this.detail); } },
      onTrackMore: (track: Track) => this.onTrackMore(track),
      onRetry: () => { if (this.detail) { this.openAlbum(this.detail); } }
    })
  }

  @Builder
  private morePage() {
    Scroll(this.shelfScroller) {
      Column({ space: 16 }) {
        Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween }) {
          ForEach(this.browseAlbums, (album: Album) => {
            Column({ space: 6 }) {
              CoverArt({ source: album.cover, edge: this.cardSize(), radius: 8 })
              Text(album.title).fontSize(12).fontColor(this.palette.textPrimary).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
              Text(album.artist).fontSize(10).fontColor(this.palette.textTertiary).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
            }.width(this.cardSize()).alignItems(HorizontalAlign.Start).margin({ bottom: 16 }).onClick(() => this.openAlbum(album))
          }, (album: Album) => album.id)
        }.width('100%')
        if (this.browseLoading) { LoadingProgress().width(30).height(30).color(this.palette.accent) }
        if (this.warning) { Text(this.warning).fontSize(12).fontColor(this.palette.warning) }
        if (!this.browseAlbums.length && !this.browseLoading && !this.warning) { Text('这里还没有专辑').fontSize(13).fontColor(this.palette.textTertiary).padding(30) }
        if (this.moreAvailable) { Button('加载更多').fontSize(12).fontColor(this.palette.textSecondary).backgroundColor(this.palette.surfaceRaised).enabled(!this.browseLoading).onClick(() => this.more()) }
      }.padding({ left: 20, right: 20, top: this.topInset + 72, bottom: 84 + this.getUIContext().px2vp(this.bottomInsetPx) }).width('100%')
    }.id('library-shelf-scroll').width('100%').height(LayoutPolicy.matchParent).align(Alignment.TopStart).scrollBar(BarState.Off)
      .onScrollEdge((side: Edge) => { if (side === Edge.Bottom) { this.more(); } })
      .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP])
  }

  @Builder
  private emptySongsContent() {
    Column() {}
  }

  private songsMenus(): HdsNavigationMenuItemOptions[] {
    if (!this.connected) { return []; }
    return [{ content: { icon: $r('app.media.ic_refresh'), label: '刷新歌曲', type: IconStyleMode.SMALL,
      componentId: 'songs-refresh', isEnabled: !this.songsLoading && !this.busy, action: () => this.onRefreshSongs() } }];
  }

  @Builder
  private pageMap(name: string, param: Object) {
    if (name === 'album-detail') {
      HdsNavDestination() { this.albumDetail() }.id('library-album-page')
        .titleMode(HdsNavDestinationTitleMode.MINI)
        .backgroundColor(this.palette.background)
        .titleBar(libraryTitleBar(this.detail?.title || '专辑', 'library-album-title', this.palette, [], () => { this.handleBack(); }))
        .bindToScrollable([this.albumScroller])
        .onBackPressed(() => this.handleBack())
        .onShown(() => {
          const routeAlbum = param as Album;
          if (routeAlbum && (!this.detail || this.detail.id !== routeAlbum.id)) { this.restoreAlbum(routeAlbum); }
        })
    } else if (name === 'album-shelf') {
      HdsNavDestination() { this.morePage() }.id('library-shelf-page')
        .titleMode(HdsNavDestinationTitleMode.MINI)
        .backgroundColor(this.palette.background)
        .titleBar(libraryTitleBar(this.shelfTitle, 'library-shelf-title', this.palette, [], () => { this.handleBack(); }))
        .bindToScrollable([this.shelfScroller])
        .onBackPressed(() => this.handleBack())
        .onShown(() => {
          const route = param as AlbumShelfRouteParam;
          if (route && route.kind && this.shelfKind !== route.kind) { this.restoreShelf(route); }
        })
    } else if (name === 'all-songs') {
      HdsNavDestination() { this.songsContent() }.id('library-songs-page')
        .titleMode(HdsNavDestinationTitleMode.MINI)
        .backgroundColor(this.palette.background)
        .titleBar(libraryTitleBar('全部歌曲', 'library-songs-title', this.palette, this.songsMenus(), () => { this.handleBack(); }))
        .bindToScrollable([this.songsScroller])
        .onBackPressed(() => this.handleBack())
    } else if (name === 'global-search') {
      HdsNavDestination() { this.searchContent() }.id('library-search-page')
        .titleMode(HdsNavDestinationTitleMode.MINI)
        .backgroundColor(this.palette.background)
        .titleBar(libraryTitleBar('搜索', 'library-search-title', this.palette, [], () => { this.handleBack(); }))
        .bindToScrollable([this.searchScroller])
        .onBackPressed(() => this.handleBack())
    }
  }

  build() {
    HdsNavigation(this.pageStack) {
      // Keep one visible root NavBar; every destination owns a native title bar
      // and binds only its own scrolling container to the shared material style.
      Column() { this.home() }.width('100%').height('100%')
    }
      .titleMode(HdsNavigationTitleMode.MINI)
      .hideBackButton(true)
      .titleBar(libraryTitleBar('音乐库', 'library-immersive-title', this.palette, [
        { content: { icon: $r('app.media.ic_search'), label: '搜索', type: IconStyleMode.SMALL, componentId: 'library-search', action: () => this.onSearch() } },
        { content: { label: '全部歌曲', type: TextStyleMode.NORMAL, componentId: 'library-all-songs', action: () => this.onSongs() } },
        { content: { icon: $r('app.media.ic_refresh'), label: '刷新曲库', type: IconStyleMode.SMALL, componentId: 'library-refresh', isEnabled: !this.loading && !this.busy, action: () => this.reload() } }
      ]))
      // HDS owns the scroll-progress transition and gradient mask; do not blur
      // the title/menu foreground or emulate it with a fixed dark overlay.
      .bindToScrollable([this.homeScroller])
      .mode(NavigationMode.Stack)
      .navDestination(this.pageMap)
      .width('100%').height('100%').backgroundColor(Color.Transparent)
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP])
      .onAreaChange((oldArea: Area, newArea: Area) => { this.viewWidth = Number(newArea.width); })
  }
}
