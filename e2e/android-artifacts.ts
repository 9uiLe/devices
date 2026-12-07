import { randomUUID } from 'node:crypto';
import { join } from 'node:path';
import { defineEngine } from 'e2e/engine';
import { run } from './device-fixtures.ts';

export type AndroidArtifacts = {
  screenshot(input: { executable: string; device: string }): Promise<string>;
};

export function androidArtifactEngine() {
  let directory: string | undefined;
  return defineEngine({
    name: 'devices-android',
    version: '1.0.0',
    spiVersion: 1,
    platform: 'android',
    workers: 1,
    async startAttempt({ artifactsDir }) {
      directory = artifactsDir;
    },
    async endAttempt() {
      directory = undefined;
    },
    fixtures: {
      androidArtifacts: context => context.fixture('androidArtifacts', {
        async screenshot({ executable, device }) {
          if (!directory) throw new Error('No active Android test attempt.');
          const filename = `final-screen-${randomUUID()}.png`;
          const path = join(directory, filename);
          await run(executable, 'screenshot', device, path);
          context.attachArtifact('download', filename);
          return path;
        },
      } satisfies AndroidArtifacts, { screenshot: { kind: 'resource', timeout: false } }),
    },
  });
}
