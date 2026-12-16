import { test, type Desktop } from '@e2e-dev/desktop';
import { expect, type Locator, type Screen } from 'e2e';
import { mkdir, stat, writeFile } from 'node:fs/promises';
import { basename, dirname, resolve } from 'node:path';
import { fixtures } from './device-fixtures.ts';
import { box, interactionTools, point } from './desktop-interaction.ts';

async function chooseDestination(
  screen: Screen, desktop: Desktop, trigger: () => Promise<void>, path: string, cancel = false,
) {
  const panel = await desktop.waitForWindow(trigger, { timeout: 30_000 });
  const save = screen.getByTestId('OKButton');
  await expect(save).toBeVisible();
  await desktop.keyboard.press('Meta+Shift+G');
  const folder = screen.getByTestId('PathTextField');
  await expect(folder).toBeVisible();
  await folder.fill(dirname(path));
  await expect(folder).toHaveValue(dirname(path));
  await desktop.keyboard.press('Enter');
  await expect(folder).toHaveCount(0);

  const filename = screen.getByTestId('saveAsNameTextField');
  await expect(filename).toBeVisible();
  await filename.fill(basename(path));
  await expect(filename).toHaveValue(basename(path));
  if (cancel) {
    await screen.getByTestId('CancelButton').tap();
  } else {
    await expect(save).toBeEnabled();
    await save.tap();
  }
  await expect(async () => expect(await panel.isClosed()).toBe(true)).toPass({ timeout: 10_000 });
}

async function expectFile(path: string) {
  await expect(async () => {
    expect((await stat(path)).size).toBeGreaterThan(0);
  }).toPass({ timeout: 15_000 });
}

const suite = process.env.DEVICES_E2E_SUITE;
if (suite === 'diagnostics') {
  test('shows the cause when Android discovery is unavailable', async ({ app, screen }) => {
    await app.open();
    const diagnostic = screen.getByRole('button', '検出時のメッセージ');
    const message = screen.getByText(/adb: adb was not found/);
    await expect(diagnostic).toBeVisible();
    await expect(message).toHaveCount(0);
    await diagnostic.tap();
    await expect(message).toBeVisible();
    if (process.env.DEVICES_E2E_SCREENSHOT === '1') await app.screenshot('detection-message');
    await diagnostic.tap();
    await expect(message).toHaveCount(0);
  });
} else {
  test(`exercises Devices with ${suite} independently`, async ({ app, desktop, screen }) => {
    test.setTimeout(240_000);
    const devices = fixtures();
    const tools = interactionTools();
    const ios = devices.members.filter(tools.ios);
    const android = devices.members.filter(id => !tools.ios(id));
    expect([ios.length, android.length]).toEqual(suite === 'ios' ? [1, 0] : suite === 'android' ? [0, 1] : [1, 1]);
    const sessionName = `Devices ${suite} E2E`;
    const media = resolve('artifacts/media');
    await mkdir(media, { recursive: true });
    await devices.expectReady();
    const installed: string[] = [];
    const preview = (id: string) => screen.getByTestId(`preview-${id}`);
    const record = (id: string) => screen.getByTestId(`recording-${id}`);
    const snapshot = async (name: string) => {
      if (process.env.DEVICES_E2E_SCREENSHOT === '1') await app.screenshot(name);
    };

    try {
      await app.open();
      await expect(screen.getByText('セッションがありません')).toBeVisible();
      const window = await desktop.window({ title: 'Devices' });
      const tapAt = async (locator: Locator, y = 0.5) => {
        await window.activate();
        await tools.tap(point(await box(locator), 0.5, y));
      };
      const sessionId = await test.step('shows only the CLI assignment in a live canvas', async () => {
        const result: unknown = JSON.parse(await tools.cli('session', 'start', sessionName, ...android, ...ios));
        if (typeof result !== 'object' || result === null || !('id' in result) || typeof result.id !== 'string') {
          throw new Error('The CLI did not return a session ID.');
        }
        await expect(screen.getByRole('heading', sessionName)).toBeVisible();
        const row = screen.getByRole('treeitem', sessionName);
        await expect(row.getByRole('image', 'iOS')).toHaveCount(ios.length);
        await expect(row.getByRole('image', 'Android')).toHaveCount(android.length);
        await expect(screen.getByTestId(/^preview-/)).toHaveCount(devices.members.length);
        for (const id of devices.members) await expect(preview(id)).toHaveAccessibleName(/ライブ映像/);

        if (ios.length && android.length) {
          const left = await box(preview(ios[0]));
          const right = await box(preview(android[0]));
          expect(left.x + left.width).toBeLessThan(right.x);
        } else {
          const canvas = await box(screen.getByTestId('session-canvas'));
          const device = await box(preview(devices.members[0]));
          expect(Math.abs(point(canvas, 0.5, 0.5).x - point(device, 0.5, 0.5).x)).toBeLessThan(5);
        }
        await snapshot('live-canvas');
        return result.id;
      });

      for (const id of devices.members) {
        await test.step(`${id} receives a tap, swipe and text from the mirror`, async () => {
          await tools.install(id);
          installed.push(id);
          await tools.launch(id);
          await tools.whileTesting(sessionId, async () => {
            await expect(screen.getByTestId('session-usage')).toHaveText('E2E 実行中');
            for (const member of devices.members) {
              await expect(screen.getByTestId(`home-${member}`)).toHaveCount(0);
              await expect(screen.getByTestId(`keyboard-${member}`)).toHaveCount(0);
              await expect(record(member)).toHaveCount(0);
            }
            await tapAt(preview(id), 0.28);
            await tools.expectGuestText(id, 'Fixture ready');
          });
          await expect(screen.getByTestId(`home-${id}`)).toBeVisible();
          await tapAt(preview(id), 0.28);
          await tools.expectGuestText(id, 'Tap received');

          const bounds = await box(preview(id));
          await tools.drag(point(bounds, 0.5, 0.81), point(bounds, 0.5, 0.58));
          await tools.expectGuestText(id, 'Swipe received');

          await tapAt(preview(id), 0.40);
          await tools.expectGuestText(id, 'Text focused');
          await screen.getByTestId(`keyboard-${id}`).tap();
          const field = screen.getByTestId('device-text');
          await field.fill('devices123');
          await screen.getByRole('button', '入力').tap();
          await tools.expectGuestText(id, 'devices123');
          await expect(field).toHaveValue('');
          await desktop.keyboard.press('Escape');
        });
      }

      await test.step('controls each device independently from its rail', async () => {
        await tools.cli('batch', 'light', ...devices.members);
        await devices.expectAppearance('light');
        const expectHome = await devices.openSettings();
        for (const [index, id] of devices.members.entries()) {
          await screen.getByTestId(`appearance-${id}`).tap();
          await devices.expectAppearance('dark', [id]);
          await devices.expectAppearance('light', devices.members.filter(other => other !== id));
          await screen.getByTestId(`appearance-${id}`).tap();
          await devices.expectAppearance('light', [id]);
          await screen.getByTestId(`home-${id}`).tap();
          await expectHome([id]);
          await devices.expectSettings(devices.members.slice(index + 1));
        }
        await expectHome();
      });

      for (const id of devices.members) {
        const platform = tools.ios(id) ? 'ios' : 'android';
        const format = tools.ios(id) ? 'mov' : 'mp4';
        const png = screen.getByTestId(`png-${id}`);
        await test.step(`${id} saves a full-size PNG and cancels a second save`, async () => {
          const reference = resolve(media, `${platform}-reference.png`);
          const output = resolve(media, `${platform}.png`);
          const cancelled = resolve(media, `${platform}-cancelled.png`);
          await tools.referencePNG(id, reference);
          await chooseDestination(screen, desktop, () => tapAt(png), output);
          await expectFile(output);
          expect(await tools.pngDimensions(output)).toBe(await tools.pngDimensions(reference));
          await expect(png).toBeEnabled();
          await chooseDestination(screen, desktop, () => tapAt(png), cancelled, true);
          const [missing] = await Promise.allSettled([stat(cancelled)]);
          expect(missing).toMatchObject({ status: 'rejected', reason: { code: 'ENOENT' } });
        });

        await test.step(`${id} records an actual screen change and saves a playable ${format}`, async () => {
          const output = resolve(media, `${platform}.${format}`);
          await tools.launch(id);
          await record(id).tap();
          await expect(record(id)).toHaveAccessibleName('録画を停止');
          for (const other of devices.members.filter(other => other !== id)) {
            await expect(record(other)).toHaveAccessibleName('録画を開始');
          }
          if (platform === 'android' && process.env.DEVICES_E2E_RECORDING_RECONNECT === '1') {
            await test.step('retains Android recording across an ADB reconnect', async () => {
              await tools.reconnectAndroid(id);
              await expect(preview(id)).toHaveAccessibleName(/ライブ映像/);
              await expect(record(id)).toHaveAccessibleName('録画を停止');
            });
          }
          await tapAt(preview(id), 0.28);
          await tools.expectGuestText(id, 'Tap received');
          await tools.expectGuestText(id, 'Animation complete');
          await chooseDestination(screen, desktop, () => tapAt(record(id)), output);
          await expectFile(output);
          const inspection = await tools.verifyVideo(output, format);
          await writeFile(resolve(media, `${platform}-video.txt`), inspection + '\n');
          await expect(record(id)).toHaveAccessibleName('録画を開始');
        });
      }

      await test.step('keeps the canvas visible after the CLI releases it', async () => {
        await tools.cli('session', 'release', sessionId);
        await expect(screen.getByRole('heading', sessionName)).toBeVisible();
        await expect(screen.getByTestId('session-usage')).toHaveCount(0);
        await expect(screen.getByTestId(/^preview-/)).toHaveCount(devices.members.length);
        for (const id of devices.members) await expect(preview(id)).toHaveAccessibleName(/ライブ映像/);
        await snapshot('released-canvas');
      });
    } finally {
      await Promise.all(installed.map(id => tools.remove(id)));
    }
  });
}
