import { Track } from '../model/Track';

// Search-only view over the already loaded server songs. Collection state is
// never a client-side filter: the favorites destination reads getStarred2.
export function filterLibraryTracks(tracks: Track[], search: string): Track[] {
  const query = search.trim().toLowerCase();
  if (!query) { return tracks.slice(); }
  return tracks.filter((track: Track) =>
    `${track.title} ${track.artist} ${track.album}`.toLowerCase().includes(query));
}
