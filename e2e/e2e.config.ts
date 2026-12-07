import { desktop } from '@e2e-dev/desktop';
import type { E2EConfig } from 'e2e';
import { androidArtifactEngine } from './android-artifacts.ts';

const name = process.env.DEVICES_E2E_SUITE ?? 'mixed';
const mode = process.env.DEVICES_E2E_MODE;
const desktopRun = mode === 'desktop';
const desktopCoverage = Boolean(process.env.DEVICES_DESKTOP_COVERAGE);
const androidAppRun = mode === 'android-app';
const tests = desktopCoverage ? 'desktop-app.e2e.ts'
  : desktopRun ? 'group.e2e.ts' : androidAppRun ? 'android-app.e2e.ts' : 'cli.e2e.ts';

export default {
  targets: [desktopRun ? { name, engine: desktop({ maxDepth: 36, physicalInput: desktopCoverage }), app: { appPath: './Devices.app' } }
    : androidAppRun ? { name, engine: androidArtifactEngine() }
    : { name, platform: 'macos' }],
  tests,
  workers: 1,
  assertionTimeout: 15_000,
  output: 'artifacts',
  trace: 'on',
} satisfies E2EConfig;
