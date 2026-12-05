import { SubsonicSong } from './Track';

export interface Album {
  id: string;
  remoteId: string;
  title: string;
  artist: string;
  cover: string;
  duration: number;
  songCount: number;
  year: number;
}

export interface AuthSession {
  url: string;
  username: string;
  token: string;
  salt: string;
  protocol: string;
}

export interface ServerInfo {
  name: string;
  version: string;
  protocol: string;
}


export interface SubsonicAlbum {
  id: string;
  name?: string;
  title?: string;
  artist?: string;
  coverArt?: string;
  duration?: number;
  songCount?: number;
  year?: number;
  song?: SubsonicSong[];
}
