export interface LyricLine { time: number; text: string; translation?: string; }
export interface LyricsDocument {
  provider: string;
  lines: LyricLine[];
  synced: boolean;
  instrumental: boolean;
}
// Lyrics are read from the connected Navidrome server only. `serverEnabled` is
// the single switch; the app has no built-in, default or fallback external
// lyric service.
export interface LyricsOptions { serverEnabled: boolean; }
export interface StructuredLyricLine { start?: number; value: string; }
export interface StructuredLyrics {
  synced?: boolean;
  offset?: number;
  lang?: string;
  line?: StructuredLyricLine[];
}
export interface ServerLyrics { structured: StructuredLyrics[]; text: string; }
export function defaultLyricsOptions(): LyricsOptions {
  return { serverEnabled: true };
}
export function readLyricsOptions(value: string): LyricsOptions {
  try {
    const parsed = JSON.parse(value) as LyricsOptions;
    if (!parsed) { return defaultLyricsOptions(); }
    // Older builds stored enable flags and addresses for external lyric
    // services. Only the server switch is read, so an upgraded install can
    // never re-enable an outside source through a stale setting.
    return { serverEnabled: parsed.serverEnabled !== false };
  } catch (_) { return defaultLyricsOptions(); }
}
