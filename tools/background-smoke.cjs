/* Foreground -> Home -> continued audio smoke test on an already-installed debug app.
 * Never unlocks the device, changes system settings, enters credentials or operates
 * an unrelated app. Run after unlocking: node tools/background-smoke.cjs
 */
const fs = require('node:fs');
const path = require('node:path');
const cp = require('node:child_process');
const hdc = process.env.HDC_PATH || 'D:/DevEco Studio/sdk/default/openharmony/toolchains/hdc.exe';
const root = path.resolve(__dirname, '..');
const output = path.join(root, '.test');
fs.mkdirSync(output, { recursive: true });
function run(args) { return cp.execFileSync(hdc, args, { encoding: 'utf8', windowsHide: true }); }
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
function ownLayout() {
  const remote = '/data/local/tmp/nightjar-background-smoke.json';
  const file = path.join(output, 'background-layout.json');
  run(['shell', 'uitest', 'dumpLayout', '-m', 'false', '-p', remote]);
  run(['file', 'recv', remote, file]);
  let nodes = [];
  try {
    const tree = JSON.parse(fs.readFileSync(file, 'utf8'));
    function walk(node) { if (node.attributes) nodes.push(node.attributes); for (const child of node.children || []) walk(child); }
    walk(tree);
    const focused = nodes.some((node) => node.type === 'TextInput' && node.focused === 'true');
    const own = nodes.find((node) => node.id === 'main-tabs' && node.visible === 'true');
    const play = nodes.find((node) => node.id === 'nav-listening' && node.hostWindowId === own?.hostWindowId);
    // Do not retain field text, account details or unrelated window trees.
    fs.writeFileSync(file, JSON.stringify({ own: !!own, focused, playBounds: play?.bounds || '' }));
    if (!own || focused || !play) throw new Error('手机不在本应用的空闲页面，已停止，未注入点击。');
    return { play, onPlayerPage: nodes.some((node) => node.text === '模式选择' && node.hostWindowId === own.hostWindowId) };
  } catch (error) {
    fs.writeFileSync(file, '{}');
    throw error;
  } finally {
    run(['shell', 'rm', '-f', remote]);
  }
}
function click(node) {
  const box = node.bounds.match(/\[(\d+),(\d+)\]\[(\d+),(\d+)\]/).slice(1).map(Number);
  run(['shell', 'uitest', 'uiInput', 'click', String(Math.floor((box[0] + box[2]) / 2)), String(Math.floor((box[1] + box[3]) / 2))]);
}
function logs(pid) { return run(['shell', 'hilog', '-x', '-P', pid, '-T', 'SimplePlayback']); }
(async () => {
  const result = run(['shell', 'aa', 'start', '-a', 'EntryAbility', '-b', 'com.nightjar.player']);
  if (!result.includes('start ability successfully')) throw new Error('系统未能打开播放器，请先解锁手机后重试；不会尝试自动解锁。');
  await sleep(1000);
  const pid = run(['shell', 'pidof', 'com.nightjar.player']).trim().split(/\s+/)[0];
  if (!/^\d+$/.test(pid)) throw new Error('播放器进程未启动。');
  let layout = ownLayout();
  if (!layout.onPlayerPage) { click(layout.play); layout = ownLayout(); }
  if (!layout.onPlayerPage) throw new Error('未能进入播放页，测试停止。');
  const existing = logs(pid);
  const alreadyActive = existing.lastIndexOf('Audio background task started') > existing.lastIndexOf('Audio background task stopped');
  if (!alreadyActive) click(layout.play);
  await sleep(2000);
  const started = logs(pid);
  if (!started.includes('Audio background task started')) throw new Error('没有观察到后台音频任务成功启动；请确认已有可播放歌曲，并查看本应用的错误提示。');
  if (started.lastIndexOf('Audio background task stopped') > started.lastIndexOf('Audio background task started')) throw new Error('音频在退后台前已经停止，请先检查文件和媒体权限。');
  ownLayout(); // Recheck ownership immediately before the Home operation.
  run(['shell', 'uitest', 'uiInput', 'keyEvent', 'Home']);
  console.log('已退至桌面，观察后台音频 35 秒…');
  await sleep(35000);
  const history = logs(pid);
  fs.writeFileSync(path.join(output, 'background-playback.log'), history);
  const fresh = history.split('\n').slice(started.split('\n').length - 1);
  const progress = fresh.filter((line) => line.includes('Background audio progressing'));
  const interrupted = fresh.some((line) => line.includes('Ability foreground=true'));
  if (!fresh.some((line) => line.includes('foreground=false')) || progress.length < 2 || interrupted) throw new Error('未能确认连续后台播放；可能被手动操作、音频焦点或系统策略打断，不能据此宣布通过。');
  console.log('PASS：前后台生命周期已记录，35 秒内后台播放持续推进（' + progress.length + ' 条进度记录）。');
  const foreground = run(['shell', 'aa', 'start', '-a', 'EntryAbility', '-b', 'com.nightjar.player']);
  if (!foreground.includes('start ability successfully')) console.log('设备可能已锁屏，未尝试解锁；可使用系统媒体卡片暂停播放。');
  console.log('音乐未被测试脚本强制停止，可自行暂停。日志：.test/background-playback.log');
})().catch((error) => { console.error(error.message); process.exitCode = 1; });
