import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { cp, mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { promisify } from "node:util";

const exec = promisify(execFile);
async function session(t) {
  const root = await mkdtemp(join(tmpdir(), "devices prepare "));
  t.after(() => rm(root, { recursive: true, force: true }));
  const bin = join(root, "node_modules/.bin");
  await mkdir(bin, { recursive: true });
  await cp(new URL("./prepare.sh", import.meta.url), join(root, "prepare.sh"));
  await cp(new URL("./fixture", import.meta.url), join(root, "fixture"), { recursive: true });
  const env = {
    PATH: bin + ":/usr/bin:/bin", DEVICES_SESSION_ID: "test-id", DEVICES_E2E_SYNC: root,
    DEVICES_IOS_ID: "simulator:test-simulator", ROOT: root,
  };
  return {
    env,
    file: (name) => readFile(join(root, name), "utf8"),
    stub: (name, body) => writeFile(join(bin, name), "#!/bin/bash\nset -eu\n" + body, { mode: 0o755 }),
    run: (...args) => exec("/bin/bash", args, { env, cwd: root, timeout: 8000 }),
  };
}

test("runner and install overlap on the assigned simulator and both are awaited", async (t) => {
  const { run, stub, file } = await session(t);
  await stub("agent-device", `
    echo "$*" > runner
    while [[ ! -f setup ]]; do sleep 0.02; done
    echo done > finished
  `);
  await run("prepare.sh", "bash", "-c", 'while [[ ! -f runner ]]; do sleep 0.02; done; echo "$1" > setup', "-", "two words");
  assert.equal(await file("runner"), "prepare ios-runner --platform ios --udid test-simulator --session devices-test-id-ios-0\n");
  assert.equal(await file("setup"), "two words\n");
  assert.equal(await file("finished"), "done\n");
});

test("preparation propagates either failure and Android alone needs no runner", async (t) => {
  const { run, stub, env } = await session(t);
  await stub("agent-device", "exit 42");
  await assert.rejects(run("prepare.sh", "true"), { code: 42 });
  await stub("agent-device", "exit 0");
  await assert.rejects(run("prepare.sh", "bash", "-c", "exit 7"), { code: 7 });
  delete env.DEVICES_IOS_ID;
  env.DEVICES_ANDROID_ID = "android:emulator-5554";
  await stub("agent-device", "exit 42");
  await run("prepare.sh", "true");
  delete env.DEVICES_E2E_SYNC;
  await assert.rejects(run("prepare.sh", "true"), /session e2e/);
});

test("only a byte-identical installed iOS fixture skips installation", async (t) => {
  const { run, stub, env, file } = await session(t);
  await stub("codesign", "exit 0");
  await stub("xcrun", `
    case "$1 $2" in
      "--sdk iphonesimulator") echo "$BUILD" > Flow.app/Flow ;;
      "simctl get_app_container") echo "$ROOT/installed" ;;
      "simctl install")
        [[ "$3" == test-simulator ]]
        echo "$BUILD" >> "$ROOT/installs"
        mkdir -p "$ROOT/installed"
        cp -R Flow.app/. "$ROOT/installed/" ;;
      *) exit 2 ;;
    esac
  `);
  for (const build of ["first", "first", "update"]) {
    env.BUILD = build;
    await run("fixture/install.sh");
  }
  assert.equal(await file("installs"), "first\nupdate\n");
});
