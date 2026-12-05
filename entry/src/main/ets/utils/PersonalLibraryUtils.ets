export function safeRadioUrl(value: string): string {
  const url = value.trim();
  return /^https?:\/\/[^\s/@?#]+(?:[/?#][^\s]*)?$/i.test(url) ? url : '';
}
