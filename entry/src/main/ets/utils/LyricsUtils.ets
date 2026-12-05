import { LyricLine, LyricsDocument, StructuredLyrics, StructuredLyricLine } from '../model/Lyrics';
const MAX_LINES: number = 2000;
const MAX_TEXT: number = 128 * 1024;

function normalize(lines: LyricLine[], synced: boolean, provider: string): LyricsDocument {
  if (synced) { lines.sort((a: LyricLine, b: LyricLine): number => a.time - b.time); }
  const grouped: LyricLine[] = [];
  for (let i = 0; i < Math.min(lines.length, MAX_LINES); i++) {
    const line = lines[i];
    const previous = grouped[grouped.length - 1];
    if (synced && previous && previous.time === line.time) {
      if (line.text && previous.text !== line.text) { previous.text = (previous.text + '\n' + line.text).substring(0, 1000); }
    } else { grouped.push({ time: line.time, text: line.text }); }
  }
  return { provider, lines: grouped, synced, instrumental: false };
}

export function parseLrc(value: string, provider: string): LyricsDocument | undefined {
  if (typeof value !== 'string' || !value.trim() || value.length > MAX_TEXT) { return undefined; }
  const raw = value.replace(/^\uFEFF/, '').replace(/\r/g, '');
  const offsetMatch = /\[offset:([+-]?\d+)\]/i.exec(raw);
  const offset = offsetMatch ? Math.max(-600000, Math.min(600000, Number(offsetMatch[1]))) : 0;
  const rows = raw.split('\n').slice(0, MAX_LINES);
  const synced: LyricLine[] = [];
  const plain: LyricLine[] = [];
  for (let i = 0; i < rows.length; i++) {
    const row = rows[i].substring(0, 2000);
    const stamps = /\[(?:(\d{1,2}):)?(\d{1,3}):(\d{2})(?:\.(\d{1,3}))?\]/g;
    let match: RegExpExecArray | null;
    const times: number[] = [];
    while ((match = stamps.exec(row)) !== null && times.length < 20) {
      const seconds = Number(match[3]);
      if (seconds >= 60) { continue; }
      const millis = Number(((match[4] || '') + '000').substring(0, 3));
      times.push(Math.max(0, ((Number(match[1] || 0) * 3600 + Number(match[2]) * 60 + seconds) * 1000) + millis - offset));
    }
    const text = row.replace(/\[(?:(\d{1,2}):)?\d{1,3}:\d{2}(?:\.\d{1,3})?\]/g, '')
      .replace(/\[(?:ar|ti|al|by|re|ve|length|offset):[^\]]*\]/gi, '').trim().substring(0, 500);
    if (times.length) {
      times.forEach((time: number) => { if (synced.length < MAX_LINES) { synced.push({ time, text }); } });
    } else if (text) { plain.push({ time: -1, text }); }
  }
  if (synced.some((line: LyricLine): boolean => !!line.text)) { return normalize(synced, true, provider); }
  return plain.length ? normalize(plain, false, provider) : undefined;
}

export function parseStructured(value: StructuredLyrics, provider: string): LyricsDocument | undefined {
  if (!value || !Array.isArray(value.line)) { return undefined; }
  const synced = value.synced === true;
  const offset = Number.isFinite(value.offset) ? Math.max(-600000, Math.min(600000, value.offset || 0)) : 0;
  const lines: LyricLine[] = [];
  value.line.slice(0, MAX_LINES).forEach((line: StructuredLyricLine) => {
    if (!line || typeof line.value !== 'string') { return; }
    if (synced && (!Number.isFinite(line.start) || (line.start || 0) < 0)) { return; }
    lines.push({ time: synced ? Math.max(0, (line.start || 0) - offset) : -1, text: line.value.substring(0, 500).trim() });
  });
  return lines.some((line: LyricLine): boolean => !!line.text) ? normalize(lines, synced, provider) : undefined;
}

export function parseStructuredTracks(tracks: StructuredLyrics[], provider: string): LyricsDocument | undefined {
  if (!Array.isArray(tracks) || !tracks.length) { return undefined; }
  const ordered = tracks.slice().sort((a: StructuredLyrics, b: StructuredLyrics): number => Number(b.synced === true) - Number(a.synced === true));
  let primary: LyricsDocument | undefined = undefined;
  let primaryIndex = -1;
  for (let i = 0; i < ordered.length; i++) {
    const parsed = parseStructured(ordered[i], provider);
    if (parsed) {
      primary = parsed;
      primaryIndex = i;
      break;
    }
  }
  if (!primary) { return undefined; }
  if (!primary.synced) { return primary; }
  for (let i = primaryIndex + 1; i < ordered.length; i++) {
    const secondary = parseStructured(ordered[i], provider);
    if (!secondary || !secondary.synced || !secondary.lines.length) { continue; }
    for (let p = 0; p < primary.lines.length; p++) {
      const target = primary.lines[p];
      let bestText = '';
      let bestDiff = 301;
      for (let s = 0; s < secondary.lines.length; s++) {
        const cand = secondary.lines[s];
        const diff = Math.abs(cand.time - target.time);
        if (diff < bestDiff) {
          bestDiff = diff;
          bestText = cand.text;
        }
      }
      if (bestText && bestText !== target.text) {
        target.translation = bestText;
      }
    }
    break;
  }
  return primary;
}

export function activeLyricIndex(document: LyricsDocument | undefined, position: number): number {
  if (!document || !document.synced || !Number.isFinite(position)) { return -1; }
  let low = 0; let high = document.lines.length - 1; let result = -1;
  while (low <= high) {
    const middle = Math.floor((low + high) / 2);
    if (document.lines[middle].time <= position) { result = middle; low = middle + 1; }
    else { high = middle - 1; }
  }
  return result;
}
