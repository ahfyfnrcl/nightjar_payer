import { http } from '@kit.NetworkKit';
import { image } from '@kit.ImageKit';
import { Track } from '../model/Track';

// Cover URLs can contain Subsonic authentication. Fetch inside the app, disable
// HTTP disk caching, and hand AVSession only bounded, decoded pixels.
export class MediaArtwork {
  private generation: number = 0;
  private request: http.HttpRequest | undefined = undefined;

  cancel(): void {
    ++this.generation;
    if (this.request) { try { this.request.destroy(); } catch (_) {} this.request = undefined; }
  }

  async placeholder(): Promise<image.PixelMap | undefined> {
    try {
      const bytes = new Uint8Array([20, 26, 31, 255]);
      return await image.createPixelMap(bytes.buffer, { size: { width: 1, height: 1 }, pixelFormat: image.PixelMapFormat.RGBA_8888 });
    } catch (_) { return undefined; }
  }

  async load(track: Track): Promise<image.PixelMap | undefined> {
    this.cancel();
    const generation = this.generation;
    let result: image.PixelMap | undefined = undefined;
    try {
      if (/^https?:\/\//i.test(track.cover)) { result = await this.remote(track.cover, generation); }
      if (generation !== this.generation) { if (result) { await result.release(); } return undefined; }
      return result;
    } catch (_) {
      if (result) { try { await result.release(); } catch (_) {} }
      // Never propagate native errors: they may include a token-bearing URL.
      return undefined;
    }
  }

  private async remote(url: string, generation: number): Promise<image.PixelMap | undefined> {
    const request = http.createHttp(); this.request = request;
    try {
      const response = await request.request(url, {
        method: http.RequestMethod.GET, expectDataType: http.HttpDataType.ARRAY_BUFFER,
        usingCache: false, connectTimeout: 5000, readTimeout: 5000, maxLimit: 4 * 1024 * 1024
      });
      if (generation !== this.generation || response.responseCode !== 200 || !(response.result instanceof ArrayBuffer) ||
        response.result.byteLength === 0 || response.result.byteLength > 4 * 1024 * 1024) { return undefined; }
      return await this.decode(response.result);
    } finally {
      if (this.request === request) { this.request = undefined; }
      try { request.destroy(); } catch (_) {}
    }
  }

  private async decode(data: ArrayBuffer): Promise<image.PixelMap | undefined> {
    let source: image.ImageSource | undefined = undefined;
    try {
      source = image.createImageSource(data);
      return await source.createPixelMap({ desiredSize: { width: 512, height: 512 } });
    } finally { if (source) { try { await source.release(); } catch (_) {} } }
  }

}
