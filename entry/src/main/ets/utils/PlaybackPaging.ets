import { Track } from '../model/Track';

// A queue entry identified by its position, not just by song id: the same song
// may appear several times in one queue and each occurrence has its own
// neighbours. `key` is the stable page identity used by the pager; `generation`
// invalidates targets captured before an external skip/mode/queue change.
export interface QueueTarget {
  track: Track;
  index: number;
  queueVersion: number;
  generation: number;
  key: string;
}

export interface QueueWindow {
  previous: QueueTarget | undefined;
  current: QueueTarget | undefined;
  next: QueueTarget | undefined;
}

export function targetKey(queueVersion: number, index: number, track: Track): string {
  return queueVersion + ':' + index + ':' + track.id;
}

export function targetFor(queue: Track[], index: number, queueVersion: number,
  generation: number): QueueTarget | undefined {
  if (index < 0 || index >= queue.length) { return undefined; }
  const track = queue[index];
  return { track: track, index: index, queueVersion: queueVersion, generation: generation,
    key: targetKey(queueVersion, index, track) };
}

export function resolveQueueIndex(queue: Track[], track: Track | undefined, index: number = -1): number {
  if (!track) { return -1; }
  if (index >= 0 && index < queue.length && queue[index].id === track.id) { return index; }
  return queue.findIndex((entry: Track) => entry.id === track.id);
}

// Resolves the page that a manual/automatic step lands on. Random mode picks a
// different queue position, and the caller caches the result so the preview and
// the eventual commit always refer to the same target.
export function stepTarget(queue: Track[], currentIndex: number, mode: number, step: number,
  queueVersion: number, generation: number, random: () => number = Math.random,
  exclude: number[] = []): QueueTarget | undefined {
  const size = queue.length;
  if (size <= 0) { return undefined; }
  // A single song has no real neighbour: never fabricate a page that would
  // replay the current song on every drag.
  if (size === 1) { return undefined; }
  const at = currentIndex >= 0 && currentIndex < size ? currentIndex : (step < 0 ? 0 : -1);
  let index = 0;
  if (at < 0) {
    // The current song is not part of this queue: next starts at the first
    // entry, previous at the last, which keeps the old button behaviour.
    index = step > 0 ? 0 : size - 1;
  } else if (mode === 2) {
    const blocked: number[] = [at].concat(exclude);
    const candidates: number[] = [];
    for (let i = 0; i < size; i++) {
      if (blocked.indexOf(i) < 0) { candidates.push(i); }
    }
    if (!candidates.length) {
      index = (at + 1) % size;
    } else {
      const pick = Math.floor(random() * candidates.length);
      index = candidates[Math.min(candidates.length - 1, Math.max(0, pick))];
    }
  } else {
    // Mode 1 (repeat one) only affects natural completion; manual steps and
    // swipes still move through the queue.
    index = (at + step + size) % size;
  }
  return targetFor(queue, index, queueVersion, generation);
}

export function buildQueueWindow(queue: Track[], currentIndex: number, mode: number,
  queueVersion: number, generation: number, random: () => number = Math.random): QueueWindow {
  const current = targetFor(queue, currentIndex, queueVersion, generation);
  if (queue.length <= 1) {
    return { previous: undefined, current: current, next: undefined };
  }
  const next = stepTarget(queue, currentIndex, mode, 1, queueVersion, generation, random);
  const previous = stepTarget(queue, currentIndex, mode, -1, queueVersion, generation, random,
    next ? [next.index] : []);
  return { previous: previous, current: current, next: next };
}

// Decides what a released drag should do: 1 = next page, -1 = previous page,
// 0 = snap back to the current song. A short but fast fling still flips.
export function resolveSwipe(offset: number, velocity: number, pageHeight: number,
  ratio: number = 0.18, velocityThreshold: number = 700): number {
  if (pageHeight <= 0 || offset === 0) { return 0; }
  const distance = Math.abs(offset);
  const upward = offset < 0;
  if (distance > pageHeight * ratio) { return upward ? 1 : -1; }
  if (upward && velocity <= -velocityThreshold) { return 1; }
  if (!upward && velocity >= velocityThreshold) { return -1; }
  return 0;
}

export interface SlotSnapshot {
  id: number;
  position: number;
  target: QueueTarget;
}

export interface SlotRotation {
  position: number;
  target: QueueTarget;
}

// Plans the three-slot rotation without touching the observed slot objects.
// The result is aligned with `slots` order. The page that was swiped in keeps
// its target and only changes position, which is what lets the renderer keep
// the already-displayed artwork instance instead of remounting it in the centre.
export function planSlotRotation(slots: SlotSnapshot[], pages: QueueTarget[], direction: number): SlotRotation[] {
  if (slots.length !== 3 || pages.length !== 3) { return []; }
  const at = (position: number): number => {
    for (let i = 0; i < slots.length; i++) {
      if (slots[i].position === position) { return i; }
    }
    return -1;
  };
  const i0 = at(0);
  const i1 = at(1);
  const i2 = at(2);
  if (i0 < 0 || i1 < 0 || i2 < 0) { return []; }
  let move = direction;
  if (move === 0) {
    if (slots[i2].target.key === pages[1].key) { move = 1; }
    else if (slots[i0].target.key === pages[1].key) { move = -1; }
  }
  const result: SlotRotation[] = [];
  for (let i = 0; i < slots.length; i++) { result.push({ position: slots[i].position, target: slots[i].target }); }
  if (move > 0) {
    result[i1] = { position: 0, target: pages[0] };
    result[i2] = { position: 1, target: pages[1] };
    result[i0] = { position: 2, target: pages[2] };
  } else if (move < 0) {
    result[i0] = { position: 1, target: pages[1] };
    result[i1] = { position: 2, target: pages[2] };
    result[i2] = { position: 0, target: pages[0] };
  } else {
    result[i0] = { position: 0, target: pages[0] };
    result[i1] = { position: 1, target: pages[1] };
    result[i2] = { position: 2, target: pages[2] };
  }
  return result;
}
