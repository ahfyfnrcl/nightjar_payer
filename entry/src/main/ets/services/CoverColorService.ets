import { http } from '@kit.NetworkKit';
import { image } from '@kit.ImageKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { RgbColor, representativeColor, smallCoverUrl } from '../utils/CoverColorUtils';

// Fetches one tiny (96px) authenticated cover, decodes it to at most 64x64 and
// keeps only the representative colour in memory. One request at a time; a new
// target cancels the old one. It never holds a PixelMap after the callback.

const CACHE_LIMIT = 80;
const MAX_BYTES = 512 * 1024;
const CONNECT_TIMEOUT_MS = 2000;
const READ_TIMEOUT_MS = 3000;
const DECODE_EDGE = 64;
const COVER_SIZE = 96;

export class CoverColorService {
  private cache: Map<string, RgbColor> = new Map<string, RgbColor>();
  private scope: string = '';
  private activeKey: string = '';
  private active: http.HttpRequest | undefined = undefined;
  private listener: ((color: RgbColor | undefined) => void) | undefined = undefined;
  private epoch: number = 0;

  // Switching accounts must not reuse colours (or an in-flight result) from the
  // previous server/user, even when the coverArtId happens to be the same.
  bindScope(scope: string): void {
    if (scope === this.scope) { return; }
    this.scope = scope;
    this.clear();
  }

  cancel(): void {
    ++this.epoch;
    this.dropActive();
  }

  clear(): void {
    ++this.epoch;
    this.dropActive();
    this.cache.clear();
  }

  cacheSize(): number {
    return this.cache.size;
  }

  // `key` must already contain the account scope (see coverIdentity).
  // A cache hit is reported synchronously; a miss keeps the current backdrop
  // visible until this request resolves, fails or times out.
  request(key: string, url: string, onResult: (color: RgbColor | undefined) => void): void {
    const small = smallCoverUrl(url, COVER_SIZE);
    if (!key || !small) { onResult(undefined); return; }
    const cached = this.cache.get(key);
    if (cached) {
      // Touch for LRU ordering.
      this.cache.delete(key);
      this.cache.set(key, cached);
      onResult(cached);
      return;
    }
    // Merge concurrent requests for the same artwork; the newest listener wins.
    if (this.activeKey === key && this.active) {
      this.listener = onResult;
      return;
    }
    this.dropActive();
    const epoch = ++this.epoch;
    this.activeKey = key;
    this.listener = onResult;
    this.fetch(key, small, epoch).catch(() => {});
  }

  private dropActive(): void {
    const request = this.active;
    this.active = undefined;
    this.activeKey = '';
    this.listener = undefined;
    if (request) {
      try { request.destroy(); } catch (_) {}
    }
  }

  private settle(epoch: number, color: RgbColor | undefined): void {
    if (epoch !== this.epoch) { return; }
    const listener = this.listener;
    this.active = undefined;
    this.activeKey = '';
    this.listener = undefined;
    if (listener) { listener(color); }
  }

  private store(key: string, color: RgbColor): void {
    this.cache.delete(key);
    this.cache.set(key, color);
    while (this.cache.size > CACHE_LIMIT) {
      const oldest = this.cache.keys().next();
      if (oldest.done || !oldest.value) { break; }
      this.cache.delete(oldest.value);
    }
  }

  private async fetch(key: string, url: string, epoch: number): Promise<void> {
    let request: http.HttpRequest | undefined = undefined;
    let source: image.ImageSource | undefined = undefined;
    let pixels: image.PixelMap | undefined = undefined;
    try {
      request = http.createHttp();
      this.active = request;
      const response = await request.request(url, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        usingCache: false,
        connectTimeout: CONNECT_TIMEOUT_MS,
        readTimeout: READ_TIMEOUT_MS,
        maxLimit: MAX_BYTES
      });
      if (epoch !== this.epoch) { return; }
      if (response.responseCode !== 200 || !(response.result instanceof ArrayBuffer)) {
        this.settle(epoch, undefined);
        return;
      }
      const raw = response.result as ArrayBuffer;
      if (raw.byteLength <= 0 || raw.byteLength > MAX_BYTES) {
        this.settle(epoch, undefined);
        return;
      }
      source = image.createImageSource(raw);
      pixels = await source.createPixelMap({
        desiredSize: { width: DECODE_EDGE, height: DECODE_EDGE },
        desiredPixelFormat: image.PixelMapFormat.RGBA_8888,
        editable: false
      });
      if (epoch !== this.epoch) { return; }
      const info = await pixels.getImageInfo();
      let order = 'rgba';
      if (info.pixelFormat === image.PixelMapFormat.BGRA_8888) { order = 'bgra'; }
      else if (info.pixelFormat !== image.PixelMapFormat.RGBA_8888) {
        this.settle(epoch, undefined);
        return;
      }
      const byteCount = pixels.getPixelBytesNumber();
      if (!(byteCount > 0) || byteCount > DECODE_EDGE * DECODE_EDGE * 4) {
        this.settle(epoch, undefined);
        return;
      }
      const buffer = new ArrayBuffer(byteCount);
      await pixels.readPixelsToBuffer(buffer);
      if (epoch !== this.epoch) { return; }
      const color = representativeColor(new Uint8Array(buffer), order);
      if (!color) {
        this.settle(epoch, undefined);
        return;
      }
      this.store(key, color);
      this.settle(epoch, color);
    } catch (error) {
      if (epoch === this.epoch) {
        hilog.warn(0, 'SimpleCover', 'Cover color extraction failed code=%{public}d', (error as BusinessError).code || 0);
        this.settle(epoch, undefined);
      }
    } finally {
      if (pixels) { try { await pixels.release(); } catch (_) {} }
      if (source) { try { await source.release(); } catch (_) {} }
      if (request) { try { request.destroy(); } catch (_) {} }
      if (this.active === request && epoch !== this.epoch) { this.active = undefined; }
    }
  }
}
