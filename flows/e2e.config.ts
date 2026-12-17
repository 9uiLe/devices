import { mobile } from "@e2e-dev/mobile";
import type { E2EConfig } from "e2e";

const env = process.env;
const session = env.DEVICES_SESSION_ID;
const ios = env.DEVICES_IOS_ID?.split(":")[1];
const android = env.DEVICES_ANDROID_ID?.split(":")[1];
if (!session || !env.DEVICES_E2E_SYNC || (!ios && !android)) {
  throw new Error("Run this flow through devices session e2e");
}

function target(platform: "ios" | "android", device: string, bundleId: string) {
  return {
    name: platform,
    engine: mobile({ platform, device, session: "devices-" + session + "-" + platform }),
    app: { bundleId },
  };
}

const targets = [
  ...(ios ? [target("ios", ios, env.IOS_APP_ID ?? "local.devices.flowlab")] : []),
  ...(android ? [target("android", android, env.ANDROID_APP_ID ?? "local.devices.flowlab")] : []),
];

export default {
  targets,
  workers: targets.length,
  video: env.DEVICES_DEVICE_VIDEO === "1" ? "retain-on-failure" : "off",
} satisfies E2EConfig;
