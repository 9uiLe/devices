import assert from "node:assert/strict";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { setTimeout as delay } from "node:timers/promises";
import { synchronizedFlow } from "./sync.mjs";

async function pair(t) {
  const directory = await mkdtemp(join(tmpdir(), "devices-sync-"));
  t.after(() => rm(directory, { recursive: true, force: true }));
  return (platform, steps, options) =>
    synchronizedFlow({ directory, platform, name: t.name, paired: true, timeout: 2000, ...options }, steps);
}

test("neither OS starts the next operation before both results are verified", async (t) => {
  const run = await pair(t);
  const verified = new Set();
  const order = [];
  function steps(os) {
    return [
      { label: "open", async run() {
        if (os === "android") await delay(50);
        verified.add(os);
      } },
      { label: "tap", async run() {
        assert.equal(verified.size, 2);
        order.push(os);
      } },
    ];
  }
  await Promise.all([run("ios", steps("ios")), run("android", steps("android"))]);
  assert.deepEqual(order.sort(), ["android", "ios"]);
});

test("single OS does not need a peer", async (t) => {
  const run = await pair(t);
  let count = 0;
  await run("android", [{ label: "tap", run: () => count++ }], { paired: false });
  assert.equal(count, 1);
});

test("a failed assertion cancels the peer before either advances", async (t) => {
  const run = await pair(t);
  const next = { label: "next", run: () => assert.fail("advanced") };
  const results = await Promise.allSettled([
    run("ios", [{ label: "tap", run: () => { throw new Error("wrong result"); } }, next]),
    run("android", [{ label: "tap", run: () => {} }, next]),
  ]);
  assert.match(results[0].reason.message, /wrong result/);
  assert.match(results[1].reason.message, /ios failed/);
});

test("out-of-order steps and a missing peer fail closed", async (t) => {
  const run = await pair(t);
  const unexpected = () => assert.fail("ran a mismatched operation");
  await Promise.all([
    assert.rejects(run("ios", [{ label: "a", run: unexpected }]), /mismatch|failed/),
    assert.rejects(run("android", [{ label: "b", run: unexpected }]), /mismatch|failed/),
  ]);
  await assert.rejects(run("ios", [{ label: "c", run: unexpected }], { name: "missing", timeout: 25 }), /Timed out/);
});
