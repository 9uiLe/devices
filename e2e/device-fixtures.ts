import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { expect } from 'e2e';

const execute = promisify(execFile);

async function readOutput(executable: string, args: string[], timeout: number) {
  const { stdout } = await execute(executable, args, { timeout, maxBuffer: 4 * 1024 * 1024 });
  return stdout;
}

export function run(executable: string, ...args: string[]) {
  const usesXCTest = args.some(id => id.startsWith('simulator:'))
    && (['describe', 'home', 'type'].includes(args[0]) || (args[0] === 'batch' && args[1] === 'home'));
  return readOutput(executable, args, usesXCTest ? 180_000 : 30_000);
}

async function expectScreens(checks: { device: string; observe: () => Promise<void> }[]) {
  const results = await Promise.allSettled(checks.map(({ observe }) => expect(observe).toPass({ timeout: 15_000 })));
  const failures = results.flatMap((result, index) => result.status === 'rejected'
    ? [`${checks[index].device}: ${String(result.reason)}`] : []);
  if (failures.length > 0) throw new Error(failures.join('\n'));
}

export function fixtures() {
  const members = (process.env.DEVICES_E2E_FIXTURES ?? '').split(' ').filter(Boolean);
  const ios = members.filter(id => id.startsWith('simulator:')).map(id => id.slice('simulator:'.length));
  const android = members.filter(id => id.startsWith('android:')).map(id => id.slice('android:'.length));
  if (members.length === 0 || members.length !== ios.length + android.length) {
    throw new Error('Supply the test devices through scripts/test-e2e.sh.');
  }

  const adb = process.env.DEVICES_ADB;
  const cli = process.env.DEVICES_E2E_CLI;
  if (!adb?.startsWith('/nix/store/') || !cli) {
    throw new Error('Run with the Nix-provided adb and the Devices CLI.');
  }

  const simctl = (...args: string[]) => run('/usr/bin/xcrun', 'simctl', ...args);
  const androidShell = (id: string, ...args: string[]) => run(adb, '-s', id, 'shell', ...args);
  const iosTree = (id: string) => run(cli, 'describe', `simulator:${id}`);
  const androidActivity = (id: string) => readOutput(adb, ['-s', id, 'shell', 'dumpsys', 'activity', 'activities'], 8_000);
  const homeIcons = /"AXUniqueId"\s*:\s*"Home screen icons"/;

  async function expectReady() {
    await Promise.all([
      ...members.map(async id => {
        const diagnostic: unknown = JSON.parse(await run(cli, 'diagnose', id));
        expect(diagnostic).toMatchObject({ deviceID: id, ready: true });
      }),
      ...ios.map(id => simctl('getenv', id, 'HOME')),
      ...android.map(async id => {
        expect((await androidShell(id, 'getprop', 'sys.boot_completed')).trim(), id).toBe('1');
      }),
    ]);
  }

  async function expectAppearance(appearance: 'light' | 'dark', selected: readonly string[] = members) {
    await expect(async () => {
      await Promise.all([
        ...ios.filter(id => selected.includes(`simulator:${id}`)).map(async id => {
          expect((await simctl('ui', id, 'appearance')).trim(), id).toBe(appearance);
        }),
        ...android.filter(id => selected.includes(`android:${id}`)).map(async id => {
          const state = await androidShell(id, 'dumpsys', 'uimode');
          expect(state, id).toMatch(new RegExp(`\\bmComputedNightMode=${appearance === 'dark'}\\b`));
        }),
      ]);
    }).toPass({ timeout: 15_000 });
  }

  async function expectSettings(selected: readonly string[] = members) {
    await expectScreens([
      ...ios.filter(id => selected.includes(`simulator:${id}`))
        .map(id => ({ device: `simulator:${id}`, observe: async () => expect(await iosTree(id)).not.toMatch(homeIcons) })),
      ...android.filter(id => selected.includes(`android:${id}`))
        .map(id => ({ device: `android:${id}`, observe: async () => {
          expect(await androidActivity(id)).toMatch(/topResumedActivity=.*\bcom\.android\.settings\//);
        } })),
    ]);
  }

  async function openSettings(launch?: (id: string, bundle: string) => Promise<string>) {
    const launchers = await Promise.all(android.map(async id => {
      const resolution = await androidShell(id, 'cmd', 'package', 'resolve-activity', '--brief',
        '-a', 'android.intent.action.MAIN', '-c', 'android.intent.category.HOME');
      const component = resolution.trim().split('\n').at(-1)?.trim();
      if (!component || !/^[\w.]+\/[\w.$]+$/.test(component)) {
        throw new Error(`Could not resolve the Android launcher for ${id}.`);
      }
      return { id, component };
    }));
    await Promise.all([
      ...ios.map(id => launch ? launch(`simulator:${id}`, 'com.apple.Preferences')
        : simctl('launch', id, 'com.apple.Preferences')),
      ...android.map(id => launch ? launch(`android:${id}`, 'com.android.settings')
        : androidShell(id, 'am', 'start', '-W', '-a', 'android.settings.SETTINGS')),
    ]);
    await expectSettings();

    return async function expectHome(selected: readonly string[] = members) {
      await expectScreens([
        ...ios.filter(id => selected.includes(`simulator:${id}`))
          .map(id => ({ device: `simulator:${id}`, observe: async () => expect(await iosTree(id)).toMatch(homeIcons) })),
        ...launchers.filter(({ id }) => selected.includes(`android:${id}`))
          .map(({ id, component }) => ({ device: `android:${id}`, observe: async () => {
            const resumed = (await androidActivity(id)).split('\n').find(line => line.includes('topResumedActivity='));
            expect(resumed ?? '').toContain(component);
          } })),
      ]);
    };
  }

  return { members, expectReady, expectAppearance, expectSettings, openSettings };
}
