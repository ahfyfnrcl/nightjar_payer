export function formatTime(milliseconds: number): string {
  const seconds = Math.floor(Math.max(0, Number.isFinite(milliseconds) ? milliseconds : 0) / 1000);
  return `${Math.floor(seconds / 60)}:${(seconds % 60).toString().padStart(2, '0')}`;
}

export function hasUrlScheme(input: string): boolean {
  return /^[a-z][a-z0-9+.-]*:\/\//i.test(input.trim());
}

// A scheme-less address is assumed to be HTTPS; the HTTP variant is only tried
// as a fallback via serverUrlCandidates.
export function normalizeServerUrl(input: string): string {
  const text = input.trim();
  const url = (hasUrlScheme(text) ? text : 'https://' + text.replace(/^\/+/, ''))
    .replace(/\/+$/, '').replace(/\/rest$/i, '');
  if (!/^https?:\/\/[^/?#\s]+(?:\/[^?#\s]*)?$/i.test(url) || /@/.test(url)) {
    throw new Error('请输入完整的 http:// 或 https:// 服务器地址，不要包含账号、查询参数或片段');
  }
  return url;
}

// Explicit schemes are used as typed; a guessed HTTPS address also yields the
// HTTP variant so http-only servers connect without the user retyping.
export function serverUrlCandidates(input: string): string[] {
  const url = normalizeServerUrl(input);
  if (hasUrlScheme(input)) { return [url]; }
  const fallback = url.replace(/^https:/i, 'http:');
  return fallback === url ? [url] : [url, fallback];
}
