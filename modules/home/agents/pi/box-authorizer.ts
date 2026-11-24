/**
 * "pi-box" link of the pi-permission-system authorizer chain, installed by
 * modules/home/agents/pi/default.nix. Under pi-box (PI_BOX=1, set by the launcher) it
 * approves the code execution tools, since nono confines what they run. In
 * plain pi it defers, so they still prompt. It only sees "ask" verdicts: denies
 * and path rules stand.
 */

import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { getAgentDir } from "@earendil-works/pi-coding-agent";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

const CODE_TOOLS = new Set(["codemode", "ctx_execute", "ctx_execute_file", "ctx_batch_execute"]);

export async function authorize(details: { accessIntent?: { surface?: string } }) {
  // The surface the rule fired on, not the tool name: a path or
  // external_directory ask raised by one of these tools must still prompt.
  const surface = details.accessIntent?.surface;
  return process.env.PI_BOX === "1" && surface !== undefined && CODE_TOOLS.has(surface)
    ? { kind: "allow" as const }
    : { kind: "defer" as const };
}

export default function (pi: ExtensionAPI) {
  let dispose: (() => void) | undefined;

  // May fire several times per session; register once.
  pi.events.on("permissions:ready", (data) => {
    const { sessionId } = data as { sessionId: string | null };
    if (dispose || !sessionId) return;
    void (async () => {
      // This file is a store symlink, so the package cannot be resolved by name.
      const service = join(getAgentDir(), "npm/node_modules/@gotgenes/pi-permission-system/src/service.ts");
      const { getPermissionsService } = await import(pathToFileURL(service).href);
      if (dispose) return;
      dispose = getPermissionsService(sessionId)?.registerAuthorizer("pi-box", authorize);
    })().catch((error) => console.error("pi-box authorizer not registered:", error));
  });

  pi.on("session_shutdown", () => {
    dispose?.();
    dispose = undefined;
  });
}
