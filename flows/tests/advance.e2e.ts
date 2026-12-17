import { execFile } from "node:child_process";
import { promisify } from "node:util";
import { test } from "@e2e-dev/mobile";
import { expect } from "e2e";
import { synchronizedFlow } from "../sync.mjs";

const rounds = Number(process.env.DEVICES_ROUNDS ?? 1);
if (!Number.isSafeInteger(rounds) || rounds < 1) throw new Error("Invalid DEVICES_ROUNDS");

for (let round = 1; round <= rounds; round++) {
  const name = "Advance through both screens " + round;
  test(name, async ({ app, screen, device }) => {
    const platform = device.unstable_raw.platform;
    const paired = Boolean(process.env.DEVICES_IOS_ID && process.env.DEVICES_ANDROID_ID);
    const cli = process.env.DEVICES_TAP_CLI;
    const target = platform === "ios" ? process.env.DEVICES_IOS_ID : process.env.DEVICES_ANDROID_ID;
    const button = screen.getByTestId("advance");
    let point: string[];
    const next = (label: string) => ({
      label,
      async prepare() {
        if (!cli) return;
        await expect(button).toBeVisible();
        await expect(button).toBeEnabled();
        const box = await button.boundingBox();
        if (!target || !box || box.width <= 0 || box.height <= 0) throw new Error("Missing advance button");
        point = ["tap", target, String(Math.floor(box.x + box.width / 2)), String(Math.floor(box.y + box.height / 2))];
      },
      async run() {
        console.log(JSON.stringify({ platform, round, label, issuedMs: performance.timeOrigin + performance.now() }));
        if (cli) await promisify(execFile)(cli, point, { timeout: 10000 });
        else await button.tap();
        await expect(screen.getByText(label)).toBeVisible();
      },
    });

    await synchronizedFlow({ directory: process.env.DEVICES_E2E_SYNC, platform, paired, name }, [
      {
        label: "Ready",
        async run() {
          const bundleId = platform === "ios" ? process.env.IOS_APP_ID : process.env.ANDROID_APP_ID;
          const ready = screen.getByText("Ready");
          // The engine's preparation may leave the fixture open or defer launch to this step.
          const reuse = round === 1 && bundleId === undefined && await ready.isVisible().catch(() => false);
          if (!reuse) await app.open();
          await expect(ready).toBeVisible();
        },
      },
      next("Done"),
      next("Finish"),
    ]);
  });
}
