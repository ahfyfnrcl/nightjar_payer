import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { AuthSession } from '../model/Library';

export class CredentialFailure extends Error {}

// App-bound, device-local credential storage. Only the Subsonic token and salt
// are kept (never the password), and only System Asset can read them back.
export class CredentialStore {
  private operation: Promise<void> = Promise.resolve();
  private alias(): Uint8Array { return new util.TextEncoder().encodeInto('nightjar.navidrome.session.v1'); }

  save(session: AuthSession): Promise<void> {
    this.operation = this.operation.catch(() => {}).then(() => this.write(session));
    return this.operation;
  }

  private async write(session: AuthSession): Promise<void> {
    const credentials: AuthSession = { url: session.url, username: session.username, token: session.token,
      salt: session.salt, protocol: session.protocol };
    const attributes: asset.AssetMap = new Map();
    attributes.set(asset.Tag.ALIAS, this.alias());
    attributes.set(asset.Tag.SECRET, new util.TextEncoder().encodeInto(JSON.stringify(credentials)));
    attributes.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
    attributes.set(asset.Tag.SYNC_TYPE, asset.SyncType.NEVER);
    attributes.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE);
    await asset.add(attributes);
  }

  async load(): Promise<AuthSession | undefined> {
    await this.operation.catch(() => {});
    const query: asset.AssetMap = new Map();
    query.set(asset.Tag.ALIAS, this.alias());
    query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
    let records: asset.AssetMap[];
    try { records = await asset.query(query); }
    catch (error) {
      if ((error as BusinessError).code === 24000002) { return undefined; }
      throw new CredentialFailure('无法读取系统凭据存储，请解锁设备后重试');
    }
    if (!records.length) { return undefined; }
    const bytes = records[0].get(asset.Tag.SECRET) as Uint8Array;
    if (!bytes) { return undefined; }
    try { return JSON.parse(new util.TextDecoder('utf-8').decodeToString(bytes)) as AuthSession; }
    catch (_) { throw new CredentialFailure('保存的凭据已损坏，请重新登录'); }
  }

  clear(): Promise<void> {
    this.operation = this.operation.catch(() => {}).then(() => this.remove());
    return this.operation;
  }

  private async remove(): Promise<void> {
    const query: asset.AssetMap = new Map();
    query.set(asset.Tag.ALIAS, this.alias());
    try { await asset.remove(query); }
    catch (error) {
      if ((error as BusinessError).code !== 24000002) { throw new CredentialFailure('无法清除系统凭据存储'); }
    }
  }
}
