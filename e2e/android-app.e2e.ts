import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { copyFile, mkdir, readFile, writeFile } from 'node:fs/promises';
import { expect, test as base } from 'e2e';
import type { AndroidArtifacts } from './android-artifacts.ts';
import { run } from './device-fixtures.ts';

const test = base.extend<{ androidArtifacts: AndroidArtifacts }>();

type Tap = { tap: string; expect: string };
type Scenario = { initial: string; steps: Tap[] };
type ScreenNode = { text: string; label: string; bounds: string };

function isTap(input: unknown): input is Tap {
  return typeof input === 'object' && input !== null && 'tap' in input && 'expect' in input
    && typeof input.tap === 'string' && input.tap.length > 0
    && typeof input.expect === 'string' && input.expect.length > 0;
}

function isScenario(input: unknown): input is Scenario {
  return typeof input === 'object' && input !== null && 'initial' in input && 'steps' in input
    && typeof input.initial === 'string' && input.initial.length > 0
    && Array.isArray(input.steps) && input.steps.length > 0 && input.steps.every(isTap);
}

function isScreenNode(input: unknown): input is ScreenNode {
  return typeof input === 'object' && input !== null && 'text' in input && 'label' in input && 'bounds' in input
    && typeof input.text === 'string' && typeof input.label === 'string' && typeof input.bounds === 'string';
}

const parseUi = `
import json, sys, xml.etree.ElementTree as ET

nodes = ET.fromstring(sys.stdin.read()).iter('node')
print(json.dumps([
    {'text': node.get('text', ''), 'label': node.get('content-desc', ''), 'bounds': node.get('bounds', '')}
    for node in nodes if node.get('package') == sys.argv[1]
]))
`;

test('installs and exercises an Android APK via the Devices CLI', async ({ androidArtifacts }) => {
  const { DEVICES_E2E_CLI: executable, DEVICES_E2E_FIXTURES: device, DEVICES_E2E_APK: apk,
    DEVICES_E2E_PACKAGE: app, DEVICES_E2E_SCENARIO: scenarioFile, DEVICES_E2E_PYTHON: python } = process.env;
  if (!executable || !device || !/^android:emulator-\d{4,5}$/.test(device) || !apk || !app || !scenarioFile || !python) {
    throw new Error('Run this test through scripts/test-e2e.sh --android-app.');
  }
  const scenario: unknown = JSON.parse(await readFile(scenarioFile, 'utf8'));
  if (!isScenario(scenario)) throw new Error('The scenario needs an initial string and one or more tap and expect pairs.');
  const cli = (...args: string[]) => run(executable, ...args);

  async function screenShowing(text: string) {
    let screen: ScreenNode[] = [];
    await expect(async () => {
      const xml = await cli('describe', device);
      const result: unknown = JSON.parse(execFileSync(python, ['-c', parseUi, app], { input: xml, encoding: 'utf8', timeout: 5_000 }));
      if (!Array.isArray(result) || !result.every(isScreenNode)) throw new Error('Invalid Android accessibility nodes.');
      expect(result.map(node => node.text), `${device} displays ${text}`).toContain(text);
      screen = result;
    }).toPass({ timeout: 15_000 });
    return screen;
  }

  await mkdir('artifacts', { recursive: true });
  await test.step('installs the APK using devices install', async () => {
    const sha256 = createHash('sha256').update(await readFile(apk)).digest('hex');
    const startedAt = new Date().toISOString();
    await cli('install', device, apk);
    const finishedAt = new Date().toISOString();
    await writeFile('artifacts/install.json', JSON.stringify({ device, app, sha256, startedAt, finishedAt }, null, 2) + '\n');
  });

  let screen = await test.step(`launches the app and sees ${scenario.initial}`, async () => {
    await cli('launch', device, app);
    return screenShowing(scenario.initial);
  });
  for (const step of scenario.steps) {
    screen = await test.step(`taps ${step.tap} and sees ${step.expect}`, async () => {
      const matches = screen.filter(node => node.text === step.tap || node.label === step.tap);
      expect(matches, `unique control on ${device}`).toHaveLength(1);
      const bounds = matches[0]?.bounds.match(/^\[(\d+),(\d+)\]\[(\d+),(\d+)\]$/);
      if (!bounds) throw new Error(`No screen bounds for ${step.tap} on ${device}.`);
      const [, left, top, right, bottom] = bounds.map(Number);
      if (right <= left || bottom <= top) throw new Error(`The control ${step.tap} has empty screen bounds.`);
      await cli('tap', device, String(Math.floor((left + right) / 2)), String(Math.floor((top + bottom) / 2)));
      return screenShowing(step.expect);
    });
  }
  await test.step('captures the final device screen', async () => {
    const path = await androidArtifacts.screenshot({ executable, device });
    await copyFile(path, 'artifacts/final-screen.png');
  });
});
