import { StructuredLyrics } from './Lyrics';
import { SubsonicAlbum } from './Library';
import { SubsonicArtists, SubsonicArtist, SubsonicGenres, SubsonicPlaylists, SubsonicPlaylist, SubsonicRadios, SubsonicStarred } from './PersonalLibrary';

export interface Track {
  id: string;
  title: string;
  artist: string;
  album: string;
  duration: number;
  uri: string;
  cover: string;
  coverArtId?: string;
  remoteId?: string;
  albumId?: string;
  artistId?: string;
  year?: number;
  genre?: string;
  suffix?: string;
  bitRate?: number;
  size?: number;
  samplingRate?: number;
  bitDepth?: number;
}

export interface ServerConfig {
  url: string;
  username: string;
}

export interface SubsonicSong {
  id: string;
  title: string;
  artist?: string;
  album?: string;
  duration?: number;
  coverArt?: string;
  albumId?: string;
  artistId?: string;
  year?: number;
  genre?: string;
  suffix?: string;
  bitRate?: number;
  size?: number;
  samplingRate?: number;
  bitDepth?: number;
}

export interface SubsonicResult {
  status: string;
  version?: string;
  type?: string;
  serverVersion?: string;
  albumList2?: SubsonicAlbumList;
  album?: SubsonicAlbum;
  randomSongs?: SubsonicSearch;
  error?: SubsonicError;
  searchResult3?: SubsonicSearch;
  song?: SubsonicSong;
  artists?: SubsonicArtists;
  artist?: SubsonicArtist;
  genres?: SubsonicGenres;
  songsByGenre?: SubsonicSearch;
  playlists?: SubsonicPlaylists;
  playlist?: SubsonicPlaylist;
  starred2?: SubsonicStarred;
  lyrics?: SubsonicLyrics;
  lyricsList?: SubsonicLyricsList;
  internetRadioStations?: SubsonicRadios;
}

export interface SubsonicError {
  code: number;
  message: string;
}

export interface SubsonicSearch {
  song?: SubsonicSong[];
  album?: SubsonicAlbum[];
  artist?: SubsonicArtist[];
}

export interface SubsonicAlbumList {
  album?: SubsonicAlbum[];
}

export interface SubsonicLyrics { value?: string; }
export interface SubsonicLyricsList { structuredLyrics?: StructuredLyrics[]; }
