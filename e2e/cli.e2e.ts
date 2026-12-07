import { mkdir, writeFile } from 'node:fs/promises';
import { expect, test } from 'e2e';
import { fixtures, run } from './device-fixtures.ts';

function timing(receipt: unknown) {
  if (typeof receipt !== 'object' || receipt === null
    || !('startedAfterMs' in receipt) || !('finishedAfterMs' in receipt)
    || typeof receipt.startedAfterMs !== 'number' || typeof receipt.finishedAfterMs !== 'number') {
    throw new Error('The CLI returned a receipt without command timing.');
  }
  return { start: receipt.startedAfterMs, end: receipt.finishedAfterMs };
}

test('controls all assigned devices via the shipped CLI', async () => {
  const devices = fixtures();
  const executable = process.env.DEVICES_E2E_CLI;
  if (!executable) throw new Error('Build the Devices CLI through scripts/test-e2e.sh.');
  const cli = (...args: string[]) => run(executable, ...args);

  await test.step('discovers all booted devices', async () => {
    await devices.expectReady();
    const inventory: unknown = JSON.parse(await cli('list', '--json'));
    expect(inventory).toMatchObject({
      devices: expect.arrayContaining(devices.members.map(id => expect.objectContaining({ id, isReady: true }))),
    });
  });

  const ios = devices.members.filter(id => id.startsWith('simulator:'));
  const android = devices.members.filter(id => id.startsWith('android:'));
  const invalidAssignments = [ios, android].filter(members => members.length > 1);
  if (devices.members.length > 2) invalidAssignments.push(devices.members.slice(0, 3));
  if (invalidAssignments.length > 0) {
    await test.step('rejects unsupported session assignments without saving a session', async () => {
      for (const members of invalidAssignments) {
        const [result] = await Promise.allSettled([cli('session', 'start', 'Invalid assignment', ...members)]);
        expect(result).toMatchObject({
          status: 'rejected',
          reason: {
            code: 1,
            stdout: '',
            stderr: 'devices: A session requires one iOS simulator, one Android emulator, or one of each.\n',
          },
        });
      }
      expect(JSON.parse(await cli('session', 'list'))).toEqual([]);
    });
  }

  const batch = async (action: 'light' | 'dark' | 'home') => {
    const receipts: unknown = JSON.parse(await cli('batch', action, ...devices.members));
    if (!Array.isArray(receipts)) throw new Error('The CLI did not return an array of receipts.');
    expect(receipts).toMatchObject(devices.members.map(id => ({ member: { id }, outcome: { completed: {} } })));
    expect(receipts).toHaveLength(devices.members.length);
    const intervals = receipts.map(timing);
    const overlapMs = Math.min(...intervals.map(item => item.end)) - Math.max(...intervals.map(item => item.start));
    await mkdir('artifacts', { recursive: true });
    await writeFile(`artifacts/${action}-receipts.json`, JSON.stringify({ overlapMs, receipts }, null, 2) + '\n');
    expect(overlapMs, `command intervals overlap for every device during ${action}`).toBeGreaterThan(0);
  };

  for (const appearance of ['light', 'dark'] as const) {
    await test.step(`sets ${appearance} appearance on every device`, async () => {
      await batch(appearance);
      await devices.expectAppearance(appearance);
    });
  }

  await test.step('returns every device from Settings to its home screen', async () => {
    const expectHome = await devices.openSettings((id, bundle) => cli('launch', id, bundle));
    await batch('home');
    await expectHome();
  });
});
