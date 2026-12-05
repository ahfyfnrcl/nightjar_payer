import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';

// Device-local app preferences only. Media comes exclusively from Navidrome;
// no local audio files or imported library entries are stored here.
export class LibraryStore {
  private store: preferences.Preferences;
  private context: common.UIAbilityContext;

  constructor(context: common.UIAbilityContext) {
    this.context = context;
    this.store = preferences.getPreferencesSync(context, { name: 'nightjar_music' });
  }

  read(key: string, fallback: string = ''): string {
    return this.store.getSync(key, fallback) as string;
  }

  async write(key: string, value: string): Promise<void> {
    await this.store.put(key, value);
    await this.store.flush();
  }
}
