import { once } from 'node:events';
import { execFileSync, spawn } from 'node:child_process';
import { writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { expect, type Locator } from 'e2e';
import { run } from './device-fixtures.ts';

export async function box(locator: Locator) {
  const bounds = await locator.boundingBox();
  if (!bounds) throw new Error('Expected a visible control with screen bounds.');
  return bounds;
}

export function point(bounds: Awaited<ReturnType<typeof box>>, x: number, y: number) {
  return { x: Math.round(bounds.x + bounds.width * x), y: Math.round(bounds.y + bounds.height * y) };
}

export function interactionTools() {
  const {
    DEVICES_E2E_CLI: executable,
    DEVICES_E2E_INTERACTION: fixtures,
    DEVICES_E2E_INTERACTION_ID: fixtureId,
    DEVICES_E2E_DESKTOP_PROBE: probe,
    DEVICES_E2E_BUNDLE: bundle,
    DEVICES_ADB: adb,
  } = process.env;
  if (!executable || !fixtures || !fixtureId || !probe || !bundle || !adb) {
    throw new Error('Start the interaction tests through scripts/test-e2e.sh --desktop-app.');
  }

  const cli = (...args: string[]) => run(executable, ...args);
  const ios = (device: string) => device.startsWith('simulator:');
  const serial = (device: string) => device.slice(device.indexOf(':') + 1);
  const simctl = (...args: string[]) => run('/usr/bin/xcrun', 'simctl', ...args);

  async function expectGuestText(device: string, text: string) {
    let tree = '';
    try {
      await expect(async () => {
        tree = await cli('describe', device);
        expect(tree.includes(text), `${device} displays "${text}"`).toBe(true);
      }).toPass({ timeout: 20_000 });
    } catch (error) {
      await writeFile(join('artifacts', `${device.replace(':', '-')}-guest-at-failure.${ios(device) ? 'json' : 'xml'}`), tree);
      throw error;
    }
  }

  return {
    cli,
    ios,
    expectGuestText,
    async whileTesting(sessionId: string, check: () => Promise<void>) {
      const child = spawn(executable, ['session', 'e2e', sessionId, '--', '/bin/cat'], {
        stdio: ['pipe', 'ignore', 'inherit'],
      });
      const closed = once(child, 'close');
      try {
        await check();
      } finally {
        child.stdin.end();
        const [code] = await closed;
        expect(code).toBe(0);
      }
    },
    async install(device: string) {
      if (ios(device)) {
        await simctl('install', serial(device), join(fixtures, 'Interaction.app'));
      } else {
        await cli('install', device, join(fixtures, 'interaction.apk'));
      }
    },
    async remove(device: string) {
      if (ios(device)) {
        await simctl('uninstall', serial(device), fixtureId);
      } else {
        await run(adb, '-s', serial(device), 'uninstall', fixtureId);
      }
    },
    async launch(device: string) {
      if (ios(device)) {
        await simctl('launch', '--terminate-running-process', serial(device), fixtureId);
      } else {
        await run(adb, '-s', serial(device), 'shell', 'am', 'start', '-S', '-W', '-n',
          `${fixtureId}/local.devices.e2e.interaction.InteractionActivity`);
      }
      await expectGuestText(device, 'Fixture ready');
    },
    async reconnectAndroid(device: string) {
      async function transportID() {
        const inventory = await run(adb, 'devices', '-l');
        const entry = inventory.split('\n').find(line => line.split(/\s+/)[0] === serial(device));
        return entry?.match(/\sdevice\s.*\btransport_id:(\d+)/)?.[1];
      }
      const previous = await transportID();
      if (!previous) throw new Error(`ADB did not report an active transport for ${device}.`);
      await run(adb, '-s', serial(device), 'reconnect', 'device');
      await run(adb, '-s', serial(device), 'wait-for-device');
      await expect(async () => {
        const current = await transportID();
        expect(Boolean(current && current !== previous)).toBe(true);
      }).toPass({ timeout: 10_000 });
    },
    async tap(point: { x: number; y: number }) {
      await run(probe, 'tap', bundle, String(point.x), String(point.y));
    },
    async drag(from: { x: number; y: number }, to: { x: number; y: number }) {
      await run(probe, 'drag', bundle, String(from.x), String(from.y), String(to.x), String(to.y));
    },
    async pngDimensions(path: string) {
      return (await run(probe, 'png', path)).trim();
    },
    async referencePNG(device: string, path: string) {
      if (ios(device)) {
        await simctl('io', serial(device), 'screenshot', path);
      } else {
        const data = execFileSync(adb, ['-s', serial(device), 'exec-out', 'screencap', '-p'],
          { timeout: 10_000, maxBuffer: 8 * 1024 * 1024 });
        await writeFile(path, data);
      }
    },
    async verifyVideo(path: string, format: 'mov' | 'mp4') {
      return (await run(probe, 'video', path, format)).trim();
    },
  };
}
