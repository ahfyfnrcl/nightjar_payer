// Pure helpers for turning AVPlayer's CACHED_DURATION estimate into a buffer
// endpoint and a remaining-ahead value. All values are milliseconds.
//
// SDK semantics (verified in @ohos.multimedia.media.d.ts):
//   BufferingInfoType.CACHED_DURATION
//   "Estimated duration, in ms, that the buffered data can be played. This event
//    is triggered once the data change amount in the buffer exceeds 500 ms."
// It is a *remaining playable duration* from the position at the moment of the
// event, not an absolute endpoint. Playback growing past that point must reduce
// the displayed amount, so we convert it to an endpoint once and derive later.

export function bufferEndpoint(position: number, cachedDuration: number, duration: number): number | undefined {
  if (!Number.isFinite(position) || position < 0) { return undefined; }
  if (!Number.isFinite(cachedDuration) || cachedDuration < 0) { return undefined; }
  const endpoint = position + cachedDuration;
  if (!Number.isFinite(endpoint)) { return undefined; }
  if (Number.isFinite(duration) && duration > 0) {
    if (position > duration) { return undefined; }
    // The estimate cannot extend past the actual song end.
    return Math.min(endpoint, duration);
  }
  return endpoint;
}

// `undefined` means unknown, 0 means a valid empty buffer.
export function bufferedAhead(endpoint: number | undefined, position: number, duration: number): number | undefined {
  if (endpoint === undefined || !Number.isFinite(endpoint)) { return undefined; }
  if (!Number.isFinite(position) || position < 0) { return undefined; }
  const ahead = endpoint - position;
  if (!Number.isFinite(ahead) || ahead < 0) { return undefined; }
  let maximum = numberOrInfinity(duration) - position;
  if (maximum < 0) { maximum = 0; }
  return Math.max(0, Math.min(ahead, maximum));
}

// Fraction of the whole track that is buffered. Returns 0 when the duration is
// unusable (radio / unknown length) so the caller can hide the layer instead of
// drawing a fake proportion.
export function bufferFraction(endpoint: number | undefined, duration: number): number {
  if (endpoint === undefined || !Number.isFinite(endpoint)) { return 0; }
  if (!Number.isFinite(duration) || duration <= 0) { return 0; }
  return Math.max(0, Math.min(1, endpoint / duration));
}

// Same units as `bufferedAhead`, but for a *measured* endpoint (AVPlayer loaded
// time ranges). An endpoint the position has already passed is a valid empty
// buffer here: the data genuinely is not ahead any more, so returning "unknown"
// would make the progress bar and the label contradict each other.
export function measuredAhead(endpoint: number | undefined, position: number, duration: number): number | undefined {
  if (endpoint === undefined || !Number.isFinite(endpoint)) { return undefined; }
  if (!Number.isFinite(position) || position < 0) { return undefined; }
  const ahead = endpoint - position;
  if (!Number.isFinite(ahead)) { return undefined; }
  let maximum = numberOrInfinity(duration) - position;
  if (maximum < 0) { maximum = 0; }
  return Math.max(0, Math.min(Math.max(0, ahead), maximum));
}

function numberOrInfinity(value: number): number {
  return Number.isFinite(value) && value > 0 ? value : Infinity;
}
