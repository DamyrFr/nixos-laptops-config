/**
 * "pi-box" link of the pi-permission-system authorizer chain, installed by
 * modules/home/agents/pi/default.nix. Under pi-box (PI_BOX=1, set by the
 * launcher) it approves every ask that reaches the chain: nono confines the
 * session, so a prompt adds nothing the sandbox does not already enforce.
 * Two exceptions:
 *  - Policy denies (sudo, force push, secret paths, ...) never reach the
 *    chain and stand unchanged.
 *  - `git push` is denied (./no-push.mjs, shared with claude-box): push from
 *    an unsandboxed session.
 * Basic access and actions are allowed outright by the policy config (see
 * default.nix), so the asks that reach this link are `git push` (denied
 * here) and unknown tools/framework fallbacks. The package's delegation
 * envelope (authority/delegation-envelope.ts) cannot cap a policy `allow`,
 * and the remaining asks are not on the excluded path surfaces. In plain pi
 * this link defers, so asks prompt exactly as before.
 */

import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { getAgentDir } from "@earendil-works/pi-coding-agent";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

// The ask as this link reads it: only the fields the push check needs. The
// real PromptPermissionDetails (authority/permission-prompter.ts) has more.
interface AskDetails {
  accessIntent?: {
    surface?: string;
    matchValues?: string[];
    askingUnits?: { command?: string }[];
  };
  command?: string;
  toolInputPreview?: string;
  payload?: {
    request?: { value?: string };
    evidence?: { text?: string }[];
  };
}

// Loaded from ~/.pi/agent/lib/no-push.mjs in the permissions:ready handler:
// this file is a store symlink (its realpath sits alone in /nix/store), so a
// static relative import cannot resolve - only absolute, like service.ts
// below. Fail-safe: while it is not loaded, this link defers (asks prompt).
let mentionsGitPush: ((command: string) => boolean) | undefined;

function isGitPushAsk(details: AskDetails, check: (command: string) => boolean): boolean {
  const intent = details.accessIntent;
  const texts: string[] = [];
  // A bash ask names the chain winner in matchValues and every asking unit
  // in askingUnits (absent when the whole command is the value).
  if (intent?.surface === "bash") {
    texts.push(...(intent.matchValues ?? []));
    for (const unit of intent.askingUnits ?? []) {
      if (unit.command) texts.push(unit.command);
    }
  }
  // Other asks (tool calls, opaque bash wrappers): the whole command, when
  // available, and the model-visible previews as a fail-closed net.
  texts.push(details.command ?? "", details.toolInputPreview ?? "");
  const request = details.payload?.request;
  if (request?.value) texts.push(request.value);
  for (const evidence of details.payload?.evidence ?? []) {
    if (evidence.text) texts.push(evidence.text);
  }
  // check already splits chains into units; every candidate text is
  // checked, since approving an ask runs the whole tool call.
  return texts.some(check);
}

export async function authorize(details: AskDetails) {
  // Not sandboxed, or the push check could not be loaded: prompts stay
  // (fail-safe: the link grants nothing it cannot check).
  const check = process.env.PI_BOX === "1" ? mentionsGitPush : undefined;
  if (!check) return { kind: "defer" as const };
  if (isGitPushAsk(details, check)) {
    return {
      kind: "deny" as const,
      reason:
        "git push (or an unrecognizable git command) is not allowed inside pi-box; push from an unsandboxed session",
    };
  }
  // nono confines whatever runs, so no prompt is needed.
  return { kind: "allow" as const };
}

export default function (pi: ExtensionAPI) {
  let dispose: (() => void) | undefined;

  // May fire several times per session; register once.
  pi.events.on("permissions:ready", (data) => {
    const { sessionId } = data as { sessionId: string | null };
    if (dispose || !sessionId) return;
    void (async () => {
      const agentDir = getAgentDir();
      // Both imports are absolute: these files and this file are store
      // symlinks, so nothing can be resolved by name or relatively.
      const [{ getPermissionsService }, pushCheck] = await Promise.all([
        import(
          pathToFileURL(
            join(agentDir, "npm/node_modules/@gotgenes/pi-permission-system/src/service.ts"),
          ).href
        ),
        import(pathToFileURL(join(agentDir, "lib/no-push.mjs")).href),
      ]);
      if (dispose) return;
      mentionsGitPush = pushCheck.mentionsGitPush;
      dispose = getPermissionsService(sessionId)?.registerAuthorizer("pi-box", authorize);
    })().catch((error) => console.error("pi-box authorizer not registered:", error));
  });

  pi.on("session_shutdown", () => {
    dispose?.();
    dispose = undefined;
  });
}
