import { HdsNavDestination, HdsNavDestinationTitleMode, HdsNavigationMenuItemOptions, IconStyleMode } from '@kit.UIDesignKit';
import { Album } from '../model/Library';
import { Track } from '../model/Track';
import { MusicArtist, MusicGenre, MusicPlaylist, RadioStation, PersonalRoute } from '../model/PersonalLibrary';
import { PersonalLibrarySource, PersonalLibraryStale } from '../services/PersonalLibrarySource';
import { SubsonicFailure } from '../services/NavidromeClient';
import { libraryTitleBar } from '../theme/LibraryNavigation';
import { ThemePalette, darkTheme } from '../theme/MusicTheme';
import { filterLibraryTracks } from '../utils/LibraryUtils';
import { formatTime } from '../utils/MusicUtils';
import { CoverArt } from './CoverArt';
import { AlbumDetailView } from './AlbumDetailView';

const ARTIST_LETTERS: string[] = [
  '#', 'A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'I', 'J', 'K', 'L',
  'M', 'N', 'O', 'P', 'Q', 'R', 'S', 'T', 'U', 'V', 'W', 'X', 'Y', 'Z'
];

@Component
export struct PersonalBrowser {
  @StorageProp('palette') palette: ThemePalette = darkTheme;
  @StorageProp('playerBottomInsetPx') bottomInsetPx: number = 0;
  @Prop route: PersonalRoute = { kind: 'songs', title: '歌曲' };
  @Prop topInset: number = 0;
  @Prop currentTrackId: string = '';
  @Prop starredAlbumIds: string[] = [];
  @Prop starredArtistIds: string[] = [];
  @Prop favoritePending: string[] = [];
  @Prop @Watch('accountChanged') accountKey: string = '';
  @Prop @Watch('contentChanged') revision: number = 0;
  source: PersonalLibrarySource | undefined = undefined;
  onNavigate: (route: PersonalRoute) => void = () => {};
  onBack: () => void = () => {};
  onSettings: () => void = () => {};
  onPlay: (track: Track, queue: Track[], index?: number) => void = () => {};
  onShufflePlay: (tracks: Track[]) => void = () => {};
  onToggleAlbumStar: (album: Album) => void = () => {};
  onToggleArtistStar: (artist: MusicArtist) => void = () => {};
  onTrackMore: (track: Track, onRemove?: () => void) => void = () => {};
  private scroller: Scroller = new Scroller();
  private epoch: number = 0;
  private selectionEpoch: number = 0;
  private loadedQuery: string = '';
  private selectionLoadedQuery: string = '';
  private hasShown: boolean = false;
  private searchTimer: number = -1;
  @State private artistAlphaIndex: number = 0;
  @State private heading: string = '';
  @State private query: string = '';
  @State private loading: boolean = false;
  @State private loadingMore: boolean = false;
  @State private error: string = '';
  @State private warning: string = '';
  @State private moreAvailable: boolean = false;
  @State private pageOffset: number = 0;
  @State private artists: MusicArtist[] = [];
  @State private albums: Album[] = [];
  @State private genres: MusicGenre[] = [];
  @State private tracks: Track[] = [];
  @State private playlists: MusicPlaylist[] = [];
  @State private radios: RadioStation[] = [];
  @State private favoriteTab: number = 0;
  @State private playlist: MusicPlaylist | undefined = undefined;
  @State private editorVisible: boolean = false;
  @State private editorMode: string = 'create';
  @State private editorName: string = '';
  @State private editorError: string = '';
  @State private saving: boolean = false;
  @State private selectionQuery: string = '';
  @State private selectionTracks: Track[] = [];
  @State private selectedTracks: Track[] = [];
  @State private selectionLoading: boolean = false;
  @State private selectionMore: boolean = false;
  @State private selectionOffset: number = 0;

  aboutToAppear(): void {
    this.heading = this.route.title;
    this.query = this.route.query || '';
    this.playlist = this.route.playlist;
    this.reload();
    if (this.route.startCreate && this.source?.snapshot().connected) { this.openEditor('create'); }
  }
  aboutToDisappear(): void {
    ++this.epoch; ++this.selectionEpoch;
    if (this.searchTimer >= 0) { clearTimeout(this.searchTimer); this.searchTimer = -1; }
  }
  private accountChanged(): void {
    ++this.epoch; ++this.selectionEpoch;
    if (this.searchTimer >= 0) { clearTimeout(this.searchTimer); this.searchTimer = -1; }
    this.artists = []; this.albums = []; this.genres = []; this.tracks = []; this.playlists = []; this.radios = [];
    this.editorVisible = false; this.loading = false;
    this.heading = '音乐库已切换'; this.error = '音乐库已切换，请返回重新打开。';
  }
  private contentChanged(): void {
    if (!this.saving && (this.route.kind === 'favorites' || this.route.kind === 'playlists' || this.route.kind === 'playlist-songs')) { this.reload(); }
  }
  private message(error: Error): string {
    return error instanceof SubsonicFailure ? error.message : '加载失败，请检查网络后重试。';
  }
  private notify(message: string): void { this.getUIContext().getPromptAction().showToast({ message, duration: 2500 }); }

  private async reload(force: boolean = false): Promise<void> {
    const source = this.source;
    if (!source) { return; }
    const epoch = ++this.epoch;
    const query = this.query; this.loadedQuery = query;
    this.loading = true; this.loadingMore = false; this.error = ''; this.warning = ''; this.pageOffset = 0; this.moreAvailable = false;
    if (force) { source.refresh(); }
    try {
      if (this.route.kind === 'artists') {
        const items = await source.artists(); if (epoch === this.epoch) { this.artists = items; }
      } else if (this.route.kind === 'albums') {
        const page = await source.albums(query); if (epoch === this.epoch) { this.albums = page.items; this.pageOffset = page.offset; this.moreAvailable = page.more; }
      } else if (this.route.kind === 'artist-albums' && this.route.artist) {
        const items = await source.artistAlbums(this.route.artist); if (epoch === this.epoch) { this.albums = items; }
      } else if (this.route.kind === 'genres') {
        const items = await source.genres(); if (epoch === this.epoch) { this.genres = items; }
      } else if (this.route.kind === 'genre-songs' && this.route.genre) {
        const page = await source.genreSongs(this.route.genre); if (epoch === this.epoch) { this.tracks = page.items; this.pageOffset = page.offset; this.moreAvailable = page.more; }
      } else if (this.route.kind === 'favorites') {
        const items = await source.favorites(); if (epoch === this.epoch) { this.tracks = items.songs; this.albums = items.albums; this.artists = items.artists; this.warning = items.warning; }
      } else if (this.route.kind === 'playlists') {
        const items = await source.playlists(); if (epoch === this.epoch) { this.playlists = items; }
      } else if (this.route.kind === 'playlist-songs' && this.route.playlist) {
        const detail = await source.playlist(this.route.playlist); if (epoch === this.epoch) { this.tracks = detail.tracks; this.playlist = detail.playlist; this.heading = detail.playlist.name; }
      } else if (this.route.kind === 'radios') {
        const items = await source.radios(); if (epoch === this.epoch) { this.radios = items; }
      } else if (this.route.kind === 'album' && this.route.album) {
        const items = await source.albumTracks(this.route.album); if (epoch === this.epoch) { this.tracks = items; }
      } else {
        const page = await source.songs(query); if (epoch === this.epoch) { this.tracks = page.items; this.pageOffset = page.offset; this.moreAvailable = page.more; }
      }
    } catch (error) {
      if (epoch === this.epoch && !(error instanceof PersonalLibraryStale)) { this.error = this.message(error as Error); }
    } finally { if (epoch === this.epoch) { this.loading = false; } }
  }

  private async more(): Promise<void> {
    const source = this.source;
    if (!source || this.loading || this.loadingMore || !this.moreAvailable) { return; }
    const epoch = this.epoch; this.loadingMore = true; this.error = '';
    try {
      if (this.route.kind === 'albums') {
        const page = await source.albums(this.loadedQuery, this.pageOffset);
        if (epoch === this.epoch) { this.albums = this.albums.concat(page.items.filter((album: Album) => !this.albums.some((known: Album) => known.id === album.id))); this.pageOffset = page.offset; this.moreAvailable = page.more; }
      } else {
        const page = this.route.kind === 'genre-songs' && this.route.genre ? await source.genreSongs(this.route.genre, this.pageOffset) : await source.songs(this.loadedQuery, this.pageOffset);
        if (epoch === this.epoch) { this.tracks = this.tracks.concat(page.items.filter((track: Track) => !this.tracks.some((known: Track) => known.id === track.id))); this.pageOffset = page.offset; this.moreAvailable = page.more; }
      }
    } catch (error) { if (epoch === this.epoch && !(error instanceof PersonalLibraryStale)) { this.error = this.message(error as Error); } }
    finally { if (epoch === this.epoch) { this.loadingMore = false; } }
  }

  private songMode(): boolean {
    return ['songs', 'genre-songs', 'playlist-songs'].includes(this.route.kind) || (this.route.kind === 'favorites' && this.favoriteTab === 0);
  }
  private albumMode(): boolean { return ['albums', 'artist-albums'].includes(this.route.kind) || (this.route.kind === 'favorites' && this.favoriteTab === 1); }
  private artistMode(): boolean { return this.route.kind === 'artists' || (this.route.kind === 'favorites' && this.favoriteTab === 2); }
  private matching(value: string): boolean { return value.toLowerCase().includes(this.query.trim().toLowerCase()); }
  private shownTracks(): Track[] { return filterLibraryTracks(this.tracks, this.query); }
  private shownAlbums(): Album[] { return this.albums.filter((album: Album) => this.matching(album.title + ' ' + album.artist)); }
  private shownArtists(): MusicArtist[] { return this.artists.filter((artist: MusicArtist) => this.matching(artist.name)); }
  private empty(): boolean {
    if (this.songMode()) { return this.shownTracks().length === 0; }
    if (this.albumMode()) { return this.shownAlbums().length === 0; }
    if (this.artistMode()) { return this.shownArtists().length === 0; }
    if (this.route.kind === 'genres') { return !this.genres.some((genre: MusicGenre) => this.matching(genre.name)); }
    if (this.route.kind === 'playlists') { return !this.playlists.some((playlist: MusicPlaylist) => this.matching(playlist.name)); }
    return !this.radios.some((radio: RadioStation) => this.matching(radio.name));
  }
  private editable(): boolean { return !!this.playlist && !!this.source?.canEdit(this.playlist); }
  private menus(): HdsNavigationMenuItemOptions[] {
    const items: HdsNavigationMenuItemOptions[] = [];
    if (this.route.kind === 'playlists') {
      items.push({ content: { icon: $r('app.media.ic_add'), label: '新建播放列表', type: IconStyleMode.SMALL, action: () => this.openEditor('create') } });
    }
    if (this.route.kind === 'playlist-songs' && this.editable()) {
      items.push({ content: { icon: $r('app.media.ic_add'), label: '添加歌曲', type: IconStyleMode.SMALL, action: () => this.openEditor('add') } });
      items.push({ content: { icon: $r('app.media.ic_more'), label: '管理播放列表', type: IconStyleMode.SMALL, action: () => this.managePlaylist() } });
    }
    items.push({ content: { icon: $r('app.media.ic_refresh'), label: '刷新', type: IconStyleMode.SMALL, isEnabled: !this.loading && !this.saving, action: () => this.reload(true) } });
    return items;
  }
  private scheduleQuerySearch(): void {
    if (this.searchTimer >= 0) { clearTimeout(this.searchTimer); }
    if (this.route.kind !== 'songs' && this.route.kind !== 'albums') { return; }
    this.searchTimer = setTimeout(() => {
      this.searchTimer = -1;
      if (this.query !== this.loadedQuery) { this.reload(); }
    }, 350);
  }
  private scrollToArtistLetter(letter: string): void {
    const list = this.shownArtists();
    if (!list.length) { return; }
    let match = -1;
    for (let i = 0; i < list.length; i++) {
      const first = list[i].name.trim().charAt(0).toUpperCase();
      const isAlpha = first >= 'A' && first <= 'Z';
      if ((letter === '#' && !isAlpha) || first === letter) {
        match = i;
        break;
      }
    }
    if (match >= 0) {
      const headerCount = (this.loading || this.error || this.empty()) ? 2 : 1;
      try { this.scroller.scrollToIndex(match + headerCount, true, ScrollAlign.START); } catch (_) {}
    }
  }
  private async removeTrackFromPlaylist(track: Track, index: number, capturedEpoch: number): Promise<void> {
    const source = this.source;
    const playlist = this.playlist;
    if (!source || !playlist || !this.editable() || this.saving) { return; }
    if (capturedEpoch !== this.epoch || index < 0 || index >= this.tracks.length || this.tracks[index].id !== track.id) {
      this.notify('播放列表已更新，请重试');
      return;
    }
    try {
      const result = await this.getUIContext().getPromptAction().showDialog({
        title: '从播放列表移除？', message: '仅从当前播放列表移除，不会删除服务器上的歌曲。',
        buttons: [{ text: '取消', color: this.palette.textTertiary }, { text: '移除', color: this.palette.danger }]
      });
      if (result.index !== 1) { return; }
      if (capturedEpoch !== this.epoch || index < 0 || index >= this.tracks.length || this.tracks[index].id !== track.id) {
        this.notify('播放列表已更新，请重试');
        return;
      }
      this.saving = true;
      try {
        await source.removeSongs(playlist, [index]);
        if (capturedEpoch === this.epoch) { this.notify('已从播放列表移除'); this.reload(); }
      } catch (error) {
        if (capturedEpoch === this.epoch && !(error instanceof PersonalLibraryStale)) { this.notify(this.message(error as Error)); }
      } finally {
        if (capturedEpoch === this.epoch) { this.saving = false; }
      }
    } catch (_) { /* User dismissed dialog. */ }
  }
  private playRadio(station: RadioStation): void {
    try { const track = this.source?.radioTrack(station); if (track) { this.onPlay(track, [track]); } }
    catch (error) { this.notify(this.message(error as Error)); }
  }

  private openEditor(mode: string): void {
    if (!this.source?.snapshot().connected) { this.notify('请先在设置中连接音乐服务器'); this.onSettings(); return; }
    if (mode !== 'create' && !this.editable()) { return; }
    this.editorMode = mode; this.editorName = mode === 'rename' ? this.playlist?.name || '' : '';
    this.editorError = ''; this.selectedTracks = []; this.selectionQuery = ''; this.selectionTracks = [];
    this.editorVisible = true;
    if (mode !== 'rename') { this.loadSelection(); }
  }
  private async loadSelection(more: boolean = false): Promise<void> {
    const source = this.source; if (!source || this.saving) { return; }
    const epoch = ++this.selectionEpoch; this.selectionLoading = true; this.editorError = '';
    const query = more ? this.selectionLoadedQuery : this.selectionQuery;
    if (!more) { this.selectionLoadedQuery = query; }
    try {
      const page = await source.songs(query, more ? this.selectionOffset : 0);
      if (epoch !== this.selectionEpoch) { return; }
      const eligible = page.items.filter((track: Track) => !!track.remoteId);
      this.selectionTracks = more ? this.selectionTracks.concat(eligible.filter((track: Track) => !this.selectionTracks.some((known: Track) => known.id === track.id))) : eligible;
      this.selectionMore = page.more; this.selectionOffset = page.offset;
    } catch (error) { if (epoch === this.selectionEpoch && !(error instanceof PersonalLibraryStale)) { this.editorError = this.message(error as Error); } }
    finally { if (epoch === this.selectionEpoch) { this.selectionLoading = false; } }
  }
  private selectTrack(track: Track, selected: boolean): void {
    this.selectedTracks = selected ? this.selectedTracks.concat([track].filter((item: Track) => !this.selectedTracks.some((known: Track) => known.id === item.id))) : this.selectedTracks.filter((known: Track) => known.id !== track.id);
  }
  private async saveEditor(): Promise<void> {
    const source = this.source; if (!source || this.saving) { return; }
    const epoch = this.epoch; this.saving = true; this.editorError = '';
    try {
      if (this.editorMode === 'create') { await source.createPlaylist(this.editorName, this.selectedTracks); }
      else if (this.playlist && this.editorMode === 'add') { await source.addSongs(this.playlist, this.selectedTracks); }
      else if (this.playlist) { await source.renamePlaylist(this.playlist, this.editorName); }
      if (epoch === this.epoch) { this.editorVisible = false; this.notify('播放列表已更新'); this.reload(); }
    } catch (error) { if (epoch === this.epoch && !(error instanceof PersonalLibraryStale)) { this.editorError = this.message(error as Error); } }
    finally { if (epoch === this.epoch) { this.saving = false; } }
  }
  private async managePlaylist(): Promise<void> {
    if (!this.editable()) { return; }
    const epoch = this.epoch;
    try {
      const result = await this.getUIContext().getPromptAction().showActionMenu({ title: '管理播放列表', buttons: [
        { text: '重命名', color: this.palette.accent }, { text: '删除播放列表', color: this.palette.danger }
      ] });
      if (epoch !== this.epoch) { return; }
      if (result.index === 0) { this.openEditor('rename'); }
      else if (result.index === 1) { this.confirmDelete(); }
    } catch (_) { /* Dismissing the action menu is not an error. */ }
  }
  private async confirmDelete(): Promise<void> {
    const source = this.source; const playlist = this.playlist;
    if (!source || !playlist || !this.editable() || this.saving) { return; }
    const epoch = this.epoch;
    try {
      const result = await this.getUIContext().getPromptAction().showDialog({ title: '删除播放列表？', message: '仅删除播放列表，不会删除服务器上的歌曲。', buttons: [
        { text: '取消', color: this.palette.textTertiary }, { text: '删除', color: this.palette.danger }
      ] });
      if (result.index !== 1 || epoch !== this.epoch) { return; }
      this.saving = true;
      try { await source.deletePlaylist(playlist); if (epoch === this.epoch) { this.notify('播放列表已删除'); this.onBack(); } }
      catch (error) { if (epoch === this.epoch) { this.error = this.message(error as Error); } }
      finally { if (epoch === this.epoch) { this.saving = false; } }
    } catch (_) { /* User dismissed confirmation. */ }
  }

  @Builder
  private row(cover: string, title: string, subtitle: string, icon: Resource, action: () => void, round: boolean = false) {
    Row({ space: 13 }) {
      if (cover) { CoverArt({ source: cover, edge: 52, radius: round ? 26 : 9 }) }
      else { Stack() { Image(icon).width(24).height(24).fillColor(this.palette.accent) }.width(52).height(52).backgroundColor(this.palette.selectedSurface).borderRadius(round ? 26 : 9) }
      Column({ space: 6 }) {
        Text(title).fontSize(15).fontColor(this.palette.textPrimary).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
        Text(subtitle).fontSize(11).fontColor(this.palette.textTertiary).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      Image($r('app.media.ic_chevron_right')).width(14).height(14).fillColor(this.palette.textMuted).opacity(0.45)
    }.width('100%').padding({ top: 11, bottom: 11 }).border({ width: { bottom: 0.5 }, color: this.palette.divider }).onClick(action)
  }

  @Builder
  private controls() {
    Column({ space: 14 }) {
      Row({ space: 10 }) {
        TextInput({ text: this.query, placeholder: this.route.kind === 'songs' ? '搜索歌曲、歌手、专辑' : '搜索' + this.route.title }).id('personal-browser-search').layoutWeight(1)
          .fontSize(13).fontColor(this.palette.textPrimary).placeholderColor(this.palette.placeholder).caretColor(this.palette.accent).backgroundColor(this.palette.surfaceInput).borderRadius(12)
          .cancelButton({ style: CancelButtonStyle.INPUT })
          .onChange((value: string) => { this.query = value; this.scheduleQuerySearch(); }).onSubmit(() => this.reload())
        Button({ type: ButtonType.Circle }) { Image($r('app.media.ic_search')).width(18).height(18).fillColor(this.palette.accent) }
          .width(38).height(38).backgroundColor(this.palette.surfaceAccent).accessibilityText('执行搜索').onClick(() => this.reload())
      }.width('100%')
      if (this.route.kind === 'artist-albums' && this.route.artist) {
        Row({ space: 12 }) {
          CoverArt({ source: this.route.artist.cover, edge: 48, radius: 24 })
          Column({ space: 3 }) {
            Text(this.route.artist.name).fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.palette.textPrimary).maxLines(1)
            Text(`${this.albums.length || this.route.artist.albumCount} 张专辑`).fontSize(11).fontColor(this.palette.textMuted)
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          Button({ type: ButtonType.Circle }) {
            Image($r('app.media.ic_heart_filled')).width(18).height(18)
              .fillColor(this.starredArtistIds.includes(this.route.artist.id) ? this.palette.tintAccent : this.palette.textMuted)
          }.width(38).height(38).backgroundColor(this.palette.surfaceRaised)
            .enabled(!this.favoritePending.includes(this.route.artist.id))
            .opacity(this.favoritePending.includes(this.route.artist.id) ? 0.5 : 1)
            .accessibilityText(this.starredArtistIds.includes(this.route.artist.id) ? '取消收藏艺术家' : '收藏艺术家')
            .onClick(() => { if (this.route.artist) { this.onToggleArtistStar(this.route.artist); } })
        }.width('100%').padding(12).backgroundColor(this.palette.glassSurface).borderRadius(14)
      }
      if (this.route.kind === 'favorites') {
        Row({ space: 8 }) {
          Button('歌曲').fontSize(12).fontColor(this.favoriteTab === 0 ? this.palette.onPrimary : this.palette.textSecondary).backgroundColor(this.favoriteTab === 0 ? this.palette.primary : this.palette.surfaceRaised).onClick(() => { this.favoriteTab = 0; })
          Button('专辑').fontSize(12).fontColor(this.favoriteTab === 1 ? this.palette.onPrimary : this.palette.textSecondary).backgroundColor(this.favoriteTab === 1 ? this.palette.primary : this.palette.surfaceRaised).onClick(() => { this.favoriteTab = 1; })
          Button('艺术家').fontSize(12).fontColor(this.favoriteTab === 2 ? this.palette.onPrimary : this.palette.textSecondary).backgroundColor(this.favoriteTab === 2 ? this.palette.primary : this.palette.surfaceRaised).onClick(() => { this.favoriteTab = 2; })
        }.width('100%')
      }
      if (this.songMode() && this.shownTracks().length) {
        Row({ space: 8 }) {
          Button('播放全部').height(36).fontSize(12).fontColor(this.palette.onPrimary).backgroundColor(this.palette.primary).onClick(() => this.onPlay(this.shownTracks()[0], this.shownTracks(), 0))
          Button({ type: ButtonType.Circle }) {
            Image($r('app.media.ic_shuffle')).width(16).height(16).fillColor(this.palette.textPrimary)
          }.width(36).height(36).backgroundColor(this.palette.surfaceRaised).accessibilityText('随机播放')
            .onClick(() => this.onShufflePlay(this.shownTracks()))
          Blank()
          Text(`${this.shownTracks().length} 首已载入`).fontSize(11).fontColor(this.palette.textMuted)
        }.width('100%')
      }
      if (this.warning) { Text(this.warning).fontSize(11).fontColor(this.palette.warning).width('100%') }
    }.width('100%').padding({ top: this.topInset + 72, bottom: 16 })
  }

  @Builder
  private status() {
    Column({ space: 14 }) {
      if (this.loading) { LoadingProgress().width(28).height(28).color(this.palette.accent) }
      if (this.error) {
        Text(this.error).fontSize(13).fontColor(this.palette.danger).textAlign(TextAlign.Center)
        Button('重试').fontSize(12).fontColor(this.palette.textSecondary).backgroundColor(this.palette.surfaceRaised).onClick(() => this.reload(true))
      } else if (!this.loading && this.empty()) {
        Image($r('app.media.ic_music')).width(34).height(34).fillColor(this.palette.textMuted)
        Text(this.query ? '没有找到匹配内容' : '这里还没有内容').fontSize(14).fontColor(this.palette.textTertiary)
      }
      if (!this.source?.snapshot().connected) {
        Text('连接音乐服务器后即可使用').fontSize(11).fontColor(this.palette.textMuted)
        Button('前往设置').fontSize(12).fontColor(this.palette.onPrimary).backgroundColor(this.palette.primary).onClick(() => this.onSettings())
      }
    }.width('100%').padding({ top: 30, bottom: 36 })
  }

  @Builder
  private artistIndexer() {
    if (this.route.kind === 'artists' && this.shownArtists().length >= 8) {
      AlphabetIndexer({ arrayValue: ARTIST_LETTERS, selected: this.artistAlphaIndex })
        .color(this.palette.textMuted).selectedColor(this.palette.onPrimary)
        .selectedBackgroundColor(this.palette.primary).popupColor(this.palette.onPrimary)
        .popupBackground(this.palette.primary).usingPopup(true)
        .font({ size: 10 }).selectedFont({ size: 10, weight: FontWeight.Bold })
        .itemSize(15).margin({ right: 2 })
        .onSelect((index: number) => {
          this.artistAlphaIndex = index;
          this.scrollToArtistLetter(ARTIST_LETTERS[index]);
        })
    }
  }

  @Builder
  private content() {
    List({ scroller: this.scroller }) {
      ListItem() { this.controls() }
      if (this.loading || this.error || this.empty()) { ListItem() { this.status() } }
      if (this.songMode()) {
        ForEach(this.shownTracks(), (track: Track, index: number) => {
          ListItem() {
            Row({ space: 12 }) {
              Text(this.currentTrackId === track.id ? '♫' : (index + 1).toString().padStart(2, '0'))
                .fontSize(11).fontColor(this.currentTrackId === track.id ? this.palette.accent : this.palette.textMuted).width(24)
              CoverArt({ source: track.cover, edge: 44, radius: 7 })
              Column({ space: 5 }) {
                Text(track.title).fontSize(14)
                  .fontColor(this.currentTrackId === track.id ? this.palette.accent : this.palette.textPrimary)
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
                Text(track.artist).fontSize(11).fontColor(this.palette.textTertiary).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
              }.layoutWeight(1).alignItems(HorizontalAlign.Start)
              Text(formatTime(track.duration)).fontSize(10).fontColor(this.palette.textMuted)
              Button({ type: ButtonType.Circle }) {
                Image($r('app.media.ic_more')).width(16).height(16).fillColor(this.palette.textMuted)
              }.width(32).height(32).backgroundColor(Color.Transparent)
                .accessibilityText('更多操作 ' + track.title)
                .onClick(() => {
                  const canRemove = this.route.kind === 'playlist-songs' && this.editable() && !this.query.trim();
                  const capturedEpoch = this.epoch;
                  this.onTrackMore(track, canRemove ? () => { this.removeTrackFromPlaylist(track, index, capturedEpoch); } : undefined);
                })
            }.width('100%').padding({ top: 11, bottom: 11 }).onClick(() => this.onPlay(track, this.shownTracks(), index))
          }
        }, (track: Track, index: number) => track.id + ':' + index)
      } else if (this.albumMode()) {
        ForEach(this.shownAlbums(), (album: Album) => {
          ListItem() { this.row(album.cover, album.title, album.artist + ' · ' + album.songCount + ' 首', $r('app.media.ic_album'), () => this.onNavigate({ kind: 'album', title: album.title, album })) }
        }, (album: Album) => album.id)
      } else if (this.artistMode()) {
        ForEach(this.shownArtists(), (artist: MusicArtist) => {
          ListItem() { this.row(artist.cover, artist.name, `${artist.albumCount} 张专辑`, $r('app.media.ic_artist'), () => this.onNavigate({ kind: 'artist-albums', title: artist.name, artist }), true) }
        }, (artist: MusicArtist) => artist.id)
      } else if (this.route.kind === 'genres') {
        ForEach(this.genres.filter((genre: MusicGenre) => this.matching(genre.name)), (genre: MusicGenre) => {
          ListItem() { this.row('', genre.name, `${genre.songCount} 首 · ${genre.albumCount} 张专辑`, $r('app.media.ic_genre'), () => this.onNavigate({ kind: 'genre-songs', title: genre.name, genre })) }
        }, (genre: MusicGenre) => genre.name)
      } else if (this.route.kind === 'playlists') {
        ForEach(this.playlists.filter((playlist: MusicPlaylist) => this.matching(playlist.name)), (playlist: MusicPlaylist) => {
          ListItem() { this.row(playlist.cover, playlist.name, `${playlist.songCount} 首 · ${formatTime(playlist.duration)}`, $r('app.media.ic_queue'), () => this.onNavigate({ kind: 'playlist-songs', title: playlist.name, playlist })) }
        }, (playlist: MusicPlaylist) => playlist.id)
      } else if (this.route.kind === 'radios') {
        ForEach(this.radios.filter((radio: RadioStation) => this.matching(radio.name)), (radio: RadioStation) => {
          ListItem() { this.row('', radio.name, '点击收听', $r('app.media.ic_radio'), () => this.playRadio(radio)) }
        }, (radio: RadioStation) => radio.id)
      }
      if (this.moreAvailable) { ListItem() { Button(this.loadingMore ? '正在加载…' : '加载更多').fontSize(12).fontColor(this.palette.textSecondary).backgroundColor(this.palette.surfaceRaised).enabled(!this.loadingMore && !this.loading).onClick(() => this.more()).margin({ top: 16, bottom: 16 }) } }
    }.id('personal-browser-list').width('100%').height(LayoutPolicy.matchParent).padding({ left: 20, right: 20 })
      .contentEndOffset(84 + this.getUIContext().px2vp(this.bottomInsetPx)).scrollBar(BarState.Off)
      .onReachEnd(() => { this.more(); })
      .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP])
      .overlay(this.artistIndexer(), { align: Alignment.End })
  }

  @Builder
  private editor() {
    Column({ space: 14 }) {
      Row().width(36).height(4).borderRadius(2).backgroundColor(this.palette.divider).margin({ top: 8 })
      Text(this.editorMode === 'create' ? '新建播放列表' : this.editorMode === 'add' ? '添加歌曲' : '重命名播放列表')
        .fontSize(18).fontWeight(FontWeight.Medium).fontColor(this.palette.textPrimary).width('100%')
      if (this.editorMode !== 'add') {
        TextInput({ text: this.editorName, placeholder: '播放列表名称' }).id('playlist-name').fontSize(14).fontColor(this.palette.textPrimary).backgroundColor(this.palette.surfaceInput)
          .maxLength(120).enabled(!this.saving).onChange((value: string) => { this.editorName = value; })
      }
      if (this.editorMode !== 'rename') {
        Text('选择歌曲（新建时可留空）').fontSize(11).fontColor(this.palette.textTertiary).width('100%')
        Row({ space: 8 }) {
          TextInput({ text: this.selectionQuery, placeholder: '搜索音乐库中的歌曲' }).layoutWeight(1).fontSize(12).fontColor(this.palette.textPrimary).backgroundColor(this.palette.surfaceInput)
            .cancelButton({ style: CancelButtonStyle.INPUT })
            .enabled(!this.saving).onChange((value: string) => { this.selectionQuery = value; }).onSubmit(() => this.loadSelection())
          Button('搜索').fontSize(12).fontColor(this.palette.accent).backgroundColor(this.palette.surfaceRaised).enabled(!this.saving).onClick(() => this.loadSelection())
        }.width('100%')
        if (this.selectionLoading) { LoadingProgress().width(22).height(22).color(this.palette.accent) }
        List() {
          ForEach(this.selectionTracks, (track: Track) => {
            ListItem() {
              Row({ space: 10 }) {
                Checkbox().select(this.selectedTracks.some((known: Track) => known.id === track.id)).selectedColor(this.palette.primary)
                  .enabled(!this.saving).onChange((selected: boolean) => this.selectTrack(track, selected))
                Column({ space: 4 }) {
                  Text(track.title).fontSize(13).fontColor(this.palette.textPrimary).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
                  Text(track.artist).fontSize(10).fontColor(this.palette.textTertiary)
                }.layoutWeight(1).alignItems(HorizontalAlign.Start)
              }.width('100%').padding({ top: 9, bottom: 9 })
            }
          }, (track: Track) => track.id)
          if (this.selectionMore) { ListItem() { Button('加载更多').fontSize(12).fontColor(this.palette.textSecondary).backgroundColor(this.palette.surfaceRaised).enabled(!this.selectionLoading && !this.saving).onClick(() => this.loadSelection(true)) } }
          if (!this.selectionLoading && !this.selectionTracks.length) { ListItem() { Text('暂无可添加的歌曲').fontSize(12).fontColor(this.palette.textTertiary).padding(20) } }
        }.layoutWeight(1).width('100%').scrollBar(BarState.Off)
          .onReachEnd(() => { if (this.selectionMore && !this.selectionLoading && !this.saving) { this.loadSelection(true); } })
      } else { Blank() }
      if (this.editorError) { Text(this.editorError).fontSize(12).fontColor(this.palette.danger).width('100%') }
      Button(this.saving ? '正在保存…' : this.editorMode === 'add' ? `添加 ${this.selectedTracks.length} 首歌曲` : '保存')
        .id('playlist-save').width('100%').height(44).fontSize(14).fontColor(this.palette.onPrimary).backgroundColor(this.palette.primary)
        .enabled(!this.saving && (this.editorMode === 'add' ? this.selectedTracks.length > 0 : !!this.editorName.trim())).onClick(() => this.saveEditor())
    }.width('100%').height('100%').padding({ left: 16, right: 16, bottom: 16 }).backgroundColor(this.palette.background)
  }

  build() {
    HdsNavDestination() {
      if (this.route.kind === 'album') {
        AlbumDetailView({ album: this.route.album, tracks: this.tracks, loading: this.loading, warning: this.error,
          topInset: this.topInset, currentTrackId: this.currentTrackId,
          starred: !!this.route.album && this.starredAlbumIds.includes(this.route.album.id),
          starBusy: !!this.route.album && this.favoritePending.includes(this.route.album.id),
          scroller: this.scroller, onRetry: () => this.reload(true),
          onToggleStar: () => { if (this.route.album) { this.onToggleAlbumStar(this.route.album); } },
          onShufflePlay: () => this.onShufflePlay(this.tracks),
          onTrackMore: (track: Track) => this.onTrackMore(track),
          onPlay: (track: Track, queue: Track[], index?: number) => this.onPlay(track, queue, index) })
      } else { this.content() }
    }.id('personal-page-' + this.route.kind).titleMode(HdsNavDestinationTitleMode.MINI)
      .backgroundColor(this.palette.background)
      .titleBar(libraryTitleBar(this.heading || this.route.title, 'personal-browser-title', this.palette, this.menus(), () => this.onBack()))
      .bindToScrollable([this.scroller])
      .onShown(() => {
        if (this.hasShown && !this.loading && !this.saving) { this.reload(); }
        this.hasShown = true;
      })
      .onBackPressed(() => { this.onBack(); return true; })
      .bindSheet($$this.editorVisible, this.editor(), { height: '85%', showClose: false, backgroundColor: this.palette.background })
  }
}
