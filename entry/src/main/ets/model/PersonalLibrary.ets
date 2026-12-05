import { Track, SubsonicSong } from './Track';
import { Album, SubsonicAlbum } from './Library';

export interface MusicArtist {
  id: string;
  remoteId: string;
  name: string;
  cover: string;
  albumCount: number;
}
export interface MusicGenre { name: string; songCount: number; albumCount: number; }
export interface MusicPlaylist {
  id: string;
  remoteId: string;
  name: string;
  owner: string;
  cover: string;
  songCount: number;
  duration: number;
  comment: string;
}
export interface RadioStation { id: string; name: string; streamUrl: string; homePageUrl: string; }
export interface FavoriteLibrary { songs: Track[]; albums: Album[]; artists: MusicArtist[]; warning: string; }
export interface GlobalSearchResult { songs: Track[]; albums: Album[]; artists: MusicArtist[]; }
export interface PlaylistDetail { playlist: MusicPlaylist; tracks: Track[]; }
export interface PersonalPage<T> { items: T[]; more: boolean; offset: number; }
export interface PersonalSnapshot {
  accountKey: string;
  connected: boolean;
  username: string;
}
export interface PersonalRoute {
  kind: string;
  title: string;
  query?: string;
  artist?: MusicArtist;
  genre?: MusicGenre;
  album?: Album;
  playlist?: MusicPlaylist;
  startCreate?: boolean;
}

export interface SubsonicArtist {
  id: string;
  name: string;
  coverArt?: string;
  albumCount?: number;
  album?: SubsonicAlbum[];
}
export interface SubsonicArtistIndex { name?: string; artist?: SubsonicArtist[]; }
export interface SubsonicArtists { index?: SubsonicArtistIndex[]; }
export interface SubsonicGenre { value: string; songCount?: number; albumCount?: number; }
export interface SubsonicGenres { genre?: SubsonicGenre[]; }
export interface SubsonicPlaylist {
  id: string;
  name: string;
  owner?: string;
  comment?: string;
  coverArt?: string;
  songCount?: number;
  duration?: number;
  entry?: SubsonicSong[];
}
export interface SubsonicPlaylists { playlist?: SubsonicPlaylist[]; }
export interface SubsonicRadio { id: string; name: string; streamUrl: string; homePageUrl?: string; }
export interface SubsonicRadios { internetRadioStation?: SubsonicRadio[]; }
export interface SubsonicStarred { song?: SubsonicSong[]; album?: SubsonicAlbum[]; artist?: SubsonicArtist[]; }
