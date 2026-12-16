import { expect, test } from 'e2e';
import { fixtures, run } from './device-fixtures.ts';

test('shows the CLI-assigned devices and controls them in one canvas', async ({ app, screen }) => {
  const devices = fixtures();
  const { members } = devices;
  const ios = members.filter(id => id.startsWith('simulator:'));
  const android = members.filter(id => id.startsWith('android:'));
  const cli = process.env.DEVICES_E2E_CLI;
  if (!cli || !process.env.DEVICES_SESSION_HOME) {
    throw new Error('Start the desktop tests through scripts/test-e2e.sh.');
  }
  await devices.expectReady();

  await app.open();
  await expect(screen.getByText('セッションがありません')).toBeVisible();
  await expect(screen.getByRole('button', '一覧を更新')).toHaveCount(0);
  await expect(screen.getByTestId('create-group')).toHaveCount(0);
  const session: unknown = JSON.parse(await run(cli, 'session', 'start', 'Devices E2E', ...android, ...ios));
  if (typeof session !== 'object' || session === null || !('id' in session) || typeof session.id !== 'string') {
    throw new Error('The CLI did not return a session ID.');
  }
  const groupRow = screen.getByRole('treeitem', /^Devices E2E\b/);
  await expect(screen.getByRole('heading', 'Devices E2E')).toBeVisible();
  await expect(groupRow).toBeVisible();
  await expect(screen.getByTestId('session-usage')).toHaveCount(0);
  await expect(screen.getByTestId('canvas-platforms')).toHaveCount(0);
  await expect(screen.getByRole('button', '全台のホーム')).toHaveCount(0);
  await expect(screen.getByText('全台の外観')).toHaveCount(0);

  const expectPlatformIcons = async (row: typeof groupRow, assigned: string[]) => {
    const hasIOS = assigned.some(id => id.startsWith('simulator:'));
    const hasAndroid = assigned.some(id => id.startsWith('android:'));
    await expect(row.getByRole('image', 'iOS')).toHaveCount(hasIOS ? 1 : 0);
    await expect(row.getByRole('image', 'Android')).toHaveCount(hasAndroid ? 1 : 0);
    await expect(row.getByRole('image')).toHaveCount(Number(hasIOS) + Number(hasAndroid));
  };

  await expectPlatformIcons(groupRow, members);

  const expectPreviews = async (visible: string[]) => {
    await expect(screen.getByTestId(/^preview-/)).toHaveCount(visible.length);
    for (const id of visible) {
      const preview = screen.getByTestId(`preview-${id}`);
      await expect(preview).toBeVisible();
      await expect(preview).toHaveAccessibleName(/ライブ映像/);
    }
    await expect(screen.getByRole('image', /ライブ映像/)).toHaveCount(0);
    await expect(screen.getByRole('button', 'Device Hub を開く')).toHaveCount(0);
  };

  await expectPreviews(members);

  await test.step('reflects the CLI agent starting and stopping in the open session', async () => {
    const status = screen.getByTestId('session-usage');
    await Promise.all([
      run(cli, 'session', 'exec', session.id, '--', '/bin/sleep', '6'),
      (async () => {
        await expect(status).toHaveText('エージェント使用中');
        await expect(groupRow.getByText('エージェント使用中')).toHaveCount(0);
      })(),
    ]);
    await expect(status).toHaveCount(0);
    await run(cli, 'session', 'renew', session.id);
  });

  await test.step('toggles appearance from each device’s controls', async () => {
    await run(cli, 'batch', 'light', ...members);
    await devices.expectAppearance('light');
    for (const appearance of ['dark', 'light'] as const) {
      for (const id of members) {
        await screen.getByTestId(`appearance-${id}`).tap();
      }
      await devices.expectAppearance(appearance);
    }
  });

  await test.step('returns each device to its home screen from its own controls', async () => {
    const expectHome = await devices.openSettings();
    for (const id of members) {
      await screen.getByTestId(`home-${id}`).tap();
    }
    await expectHome();
  });

  if (process.env.DEVICES_E2E_SCREENSHOT === '1') await app.screenshot('group-canvas');

  if (ios.length > 0 && android.length > 0) {
    await run(cli, 'session', 'release', session.id);
    await test.step('keeps the released session visible without a status label', async () => {
      await groupRow.tap();
      await expect(screen.getByRole('heading', 'Devices E2E')).toBeVisible();
      await expectPlatformIcons(groupRow, members);
      await expect(screen.getByTestId('session-usage')).toHaveCount(0);
      await expectPreviews(members);
      if (process.env.DEVICES_E2E_SCREENSHOT === '1') await app.screenshot('released-canvas');
    });
    await run(cli, 'session', 'close', session.id);
    await expect(groupRow).toHaveCount(0);
    await expect(screen.getByTestId(/^preview-/)).toHaveCount(0);
    for (const assignment of [
      { name: 'iOS E2E', row: /^iOS E2E/, members: ios, screenshot: 'ios-only' },
      { name: 'Android E2E', row: /^Android E2E/, members: android, screenshot: 'android-only' },
    ]) {
      await test.step(`shows only the devices assigned to ${assignment.name} by the CLI`, async () => {
        await run(cli, 'session', 'start', assignment.name, ...assignment.members);
        const row = screen.getByRole('treeitem', assignment.row);
        await row.tap();
        await expectPlatformIcons(row, assignment.members);
        await expect(screen.getByRole('heading', assignment.name)).toBeVisible();
        await expectPreviews(assignment.members);
        if (process.env.DEVICES_E2E_SCREENSHOT === '1') await app.screenshot(assignment.screenshot);
      });
    }
  }
});
