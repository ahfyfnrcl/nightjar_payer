// Pure aggregation for the local listening-stats card. Timestamps are ms.
//
// The app only talks to a Subsonic server, whose API exposes no history, so
// these numbers come from plays this device observed. The store keeps raw
// events; every window/streak/insight value below is derived on demand.

export interface PlayEvent {
  at: number;
  artist: string;
  album: string;
  ms: number;
}

export interface ListeningSnapshot {
  plays: PlayEvent[];
  favorites: number[];
}

export interface TopStatItem {
  name: string;
  count: number;
  minutes: number;
}

export interface ListeningSummary {
  plays: number;
  minutes: number;
  artists: number;
  albums: number;
  favorites: number;
  streak: number;
  // Daily play counts for the selected window and the equally long window
  // before it (the dashed comparison line).
  current: number[];
  previous: number[];
  busiestHour: number;
  busiestWeekday: number;
  topArtists: TopStatItem[];
  topAlbums: TopStatItem[];
  empty: boolean;
}

const DAY_MS = 24 * 60 * 60 * 1000;

export function startOfDay(at: number): number {
  const date = new Date(at);
  date.setHours(0, 0, 0, 0);
  return date.getTime();
}

function emptyDays(count: number): number[] {
  const days: number[] = [];
  for (let i = 0; i < count; i++) { days.push(0); }
  return days;
}

function addTopCount(map: Map<string, TopStatItem>, name: string, ms: number): void {
  if (!name) { return; }
  const mins = Math.max(0, ms) / 60000;
  const existing = map.get(name);
  if (existing) {
    existing.count += 1;
    existing.minutes += mins;
  } else {
    map.set(name, { name, count: 1, minutes: mins });
  }
}

function topEntries(map: Map<string, TopStatItem>, limit: number): TopStatItem[] {
  const items: TopStatItem[] = [];
  map.forEach((item: TopStatItem) => {
    items.push({ name: item.name, count: item.count, minutes: Math.round(item.minutes) });
  });
  items.sort((a: TopStatItem, b: TopStatItem): number => {
    if (b.count !== a.count) { return b.count - a.count; }
    return b.minutes - a.minutes;
  });
  return items.slice(0, limit);
}

export function summarize(snapshot: ListeningSnapshot, now: number, windowDays: number): ListeningSummary {
  const days = Math.max(1, Math.min(90, Math.floor(windowDays)));
  const today = startOfDay(now);
  const windowStart = today - (days - 1) * DAY_MS;
  const previousStart = windowStart - days * DAY_MS;
  const current = emptyDays(days);
  const previous = emptyDays(days);
  const artists = new Set<string>();
  const albums = new Set<string>();
  const artistTotals = new Map<string, TopStatItem>();
  const albumTotals = new Map<string, TopStatItem>();
  const hours: number[] = [];
  for (let i = 0; i < 24; i++) { hours.push(0); }
  const weekdays: number[] = [];
  for (let i = 0; i < 7; i++) { weekdays.push(0); }

  let plays = 0;
  let minutes = 0;
  const events = snapshot.plays;
  for (let i = 0; i < events.length; i++) {
    const event = events[i];
    if (!Number.isFinite(event.at) || event.at < previousStart || event.at > now + DAY_MS) { continue; }
    const day = startOfDay(event.at);
    const index = Math.floor((day - windowStart) / DAY_MS);
    if (index < 0 || index >= days) {
      const older = Math.floor((day - previousStart) / DAY_MS);
      if (older >= 0 && older < days) { previous[older]++; }
      continue;
    }
    current[index]++;
    plays++;
    minutes += Math.max(0, event.ms) / 60000;
    if (event.artist) { artists.add(event.artist); addTopCount(artistTotals, event.artist, event.ms); }
    if (event.album) { albums.add(event.album); addTopCount(albumTotals, event.album, event.ms); }
    const date = new Date(event.at);
    hours[date.getHours()]++;
    weekdays[(date.getDay() + 6) % 7]++;
  }

  let favorites = 0;
  for (let i = 0; i < snapshot.favorites.length; i++) {
    const at = snapshot.favorites[i];
    if (Number.isFinite(at) && at >= windowStart && at <= now) { favorites++; }
  }

  // A streak survives midnight: an empty today still counts yesterday's run.
  let streak = 0;
  let cursor = current[days - 1] > 0 ? today : today - DAY_MS;
  for (let i = 0; i <= days + 1; i++) {
    const index = Math.floor((cursor - windowStart) / DAY_MS);
    if (index < 0 || index >= days || current[index] <= 0) { break; }
    streak++;
    cursor -= DAY_MS;
  }

  let busiestHour = -1;
  let bestHour = 0;
  for (let i = 0; i < 23; i++) {
    const block = hours[i] + hours[i + 1];
    if (block > bestHour) { bestHour = block; busiestHour = i; }
  }
  let busiestWeekday = -1;
  let bestDay = 0;
  for (let i = 0; i < 7; i++) {
    if (weekdays[i] > bestDay) { bestDay = weekdays[i]; busiestWeekday = i; }
  }

  return {
    plays, minutes: Math.round(minutes), artists: artists.size, albums: albums.size, favorites, streak,
    current, previous, busiestHour, busiestWeekday,
    topArtists: topEntries(artistTotals, 3),
    topAlbums: topEntries(albumTotals, 3),
    empty: plays === 0
  };
}
