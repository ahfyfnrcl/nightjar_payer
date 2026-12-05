import { describe, it, expect } from '@ohos/hypium';
import { formatTime, normalizeServerUrl, fileDisplayName } from '../../main/ets/utils/MusicUtils';

export default function localUnitTest() {
  describe('MusicUtils', () => {
    it('format_playback_time', 0, () => {
      expect(formatTime(61000)).assertEqual('1:01');
      expect(formatTime(-1)).assertEqual('0:00');
      expect(formatTime(Number.NaN)).assertEqual('0:00');
      expect(formatTime(3600000)).assertEqual('60:00');
    });
    it('normalize_reverse_proxy_url', 0, () => {
      expect(normalizeServerUrl(' https://music.example.com/navidrome/rest/ '))
        .assertEqual('https://music.example.com/navidrome');
    });
    it('reject_credential_urls', 0, () => {
      let rejected = false;
      try {
        normalizeServerUrl('https://user:password@example.com');
      } catch (_) {
        rejected = true;
      }
      expect(rejected).assertTrue();
    });
    it('decode_local_audio_filename', 0, () => {
      expect(fileDisplayName('file:///music/%E5%A4%9C%E6%9B%B2.flac')).assertEqual('夜曲');
      expect(fileDisplayName('file:///music/100%.mp3')).assertEqual('100%');
    });
  });
}
