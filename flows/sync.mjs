import { createHash } from "node:crypto";
import { link, readFile, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";

/** @param {string} path */
async function readMarker(path) {
  try {
    return JSON.parse(await readFile(path, "utf8"));
  } catch (error) {
    if (error instanceof Error && "code" in error && error.code === "ENOENT") return null;
    throw error;
  }
}

// Publish atomically and refuse to reuse a checkpoint from the same run.
/** @param {string} path @param {string | true} value */
async function publish(path, value) {
  const temporary = path + ".pending";
  await writeFile(temporary, JSON.stringify(value), { flag: "wx" });
  await link(temporary, path);
}

/**
 * @param {{directory?: string, platform: "ios" | "android", paired: boolean, name: string, timeout?: number}} options
 * @param {{label: string, prepare?: () => Promise<void>, run: () => Promise<void>}[]} steps
 */
export async function synchronizedFlow({ directory, platform, paired, name, timeout = 30000 }, steps) {
  if (!directory || !["ios", "android"].includes(platform)) throw new Error("Missing Devices session");
  const peer = platform === "ios" ? "android" : "ios";
  const prefix = join(directory, createHash("sha256").update(name).digest("hex"));
  /** @param {string} os */
  const failure = (os) => prefix + "-" + os + ".failed";
  let sequence = 0;

  /** @param {string} label */
  async function checkpoint(label) {
    if (!paired) return;
    const key = prefix + "-" + sequence++ + "-";
    const deadline = performance.now() + timeout;
    await publish(key + platform, label);
    do {
      if (await readMarker(failure(peer))) throw new Error(peer + " failed before " + label);
      const other = await readMarker(key + peer);
      if (other !== null) {
        if (other !== label) throw new Error("Step mismatch: " + label + " / " + other);
        return;
      }
      await delay(3);
    } while (performance.now() < deadline);
    throw new Error("Timed out waiting for " + peer + " at " + label);
  }

  try {
    for (const { label, prepare, run } of steps) {
      await prepare?.();
      await checkpoint("start " + label);
      await run();
      await checkpoint("complete " + label);
    }
    await checkpoint("end");
  } catch (error) {
    if (paired) await publish(failure(platform), true).catch(() => {});
    throw error;
  }
}
