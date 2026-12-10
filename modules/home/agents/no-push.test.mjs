/**
 * Tests for no-push.mjs, the shared "no git push out of the nono sandbox"
 * check (pi-box authorizer + claude-box PreToolUse hook).
 *
 * Run directly: `node modules/home/agents/no-push.test.mjs`
 * Run by `nix flake check`: flake.nix copies no-push.mjs and this file into
 * one directory (so the relative import works in the store) and executes
 * this file at build time.
 *
 * Fail-closed is the contract: anything that cannot be proven push-free is
 * denied. When editing no-push.mjs, keep these tables in sync - they are the
 * only thing pinning the walk's un-deny decisions.
 */

import { deepEqual, equal, ok } from "node:assert";
import { spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { mentionsGitPush } from "./no-push.mjs";

const check = fileURLToPath(import.meta.url);
const hook = fileURLToPath(import.meta.url).replace(/no-push\.test\.mjs$/, "no-push.mjs");

// Commands that MUST be denied: plain pushes, wrappers, and everything the
// token walk cannot prove push-free (fail-closed).
const DENY = [
  // Plain and flag-wrapped pushes.
  "git push",
  "git push origin main",
  "git -C ~/src push origin",
  "git --git-dir=.git push",
  "git --no-pager push",
  "git -c core.pager=x push origin",
  "GIT_DIR=. git push",
  "rtk git push origin main",
  "/nix/store/xxx-git-2.40/bin/git push",
  "git push --force origin main",
  "git push origin +refs/heads/x",
  "git push origin main --force-with-lease",
  // Chains: every unit must be checked.
  "cd src && git push",
  "git fetch && git push origin main",
  "echo hi; git push",
  "git status & git push",
  // Subshells, quotes, indirection.
  "$(git push origin)",
  "xargs git push",
  "sh -c 'git push'",
  "git \"push\" origin",
  "git \\\npush origin",
  "git status $(git push)",
  "git log `git push`",
  "git rebase -x 'git push' HEAD~2",
  "git bisect run sh -c 'git push'",
  "git config core.fsmonitor \"sh -c 'git push'\"",
  // Pushes without the word, and aliases (fail-closed on the unknown).
  "git p4 push",
  "git svn dcommit",
  "git lfs push origin main",
  "git send-pack host repo",
  "git receive-pack",
  "git -c alias.p=push p origin main",
  "git p origin main",
  "git ci -m x",
  "git ftp push",
];

// Commands that MUST be allowed: proven non-push subcommands (the walk's
// un-deny cases) and git-less commands.
const ALLOW = [
  // The walk's false friends.
  "git stash push -m wip",
  "git stash push",
  "git stash pop",
  "git log --grep push",
  "git log --grep=push origin/main",
  "git commit -m 'push later'",
  "git commit -m \"fix: retry push sync\"",
  "git notes add -m 'push'",
  "git tag push-v1",
  "git config alias.p push",
  "git config core.fsmonitor /usr/bin/fsmonitor--daemon",
  // Ordinary commands, git and not.
  "git status",
  "git diff --stat",
  "git branch -D x",
  "git reset --hard HEAD~1",
  "git ls-remote --upload-pack=x origin",
  "git ls-files",
  "git ls-tree HEAD",
  "git last-modified",
  "git -c core.pager=x log",
  "git rev-parse HEAD",
  "git for-each-ref",
  "git maintenance run",
  "git send-email HEAD~1",
  "git request-pull v1 origin main",
  "git update-ref refs/heads/x",
  "git -C x",
  "git add -A && git commit -m x",
  "gh pr view 12",
  "kubectl get pods",
  "nix flake check",
  "echo 'no push today'",
  "echo pushee",
];

let failures = 0;
for (const command of DENY) {
  if (!mentionsGitPush(command)) {
    failures += 1;
    console.error(`MISSDENY  ${JSON.stringify(command)}`);
  }
}
for (const command of ALLOW) {
  if (mentionsGitPush(command)) {
    failures += 1;
    console.error(`FALSEDENY ${JSON.stringify(command)}`);
  }
}
equal(failures, 0, `${failures} table case(s) failed`);

// Hook mode (claude-box): run no-push.mjs directly with a payload on stdin.
// Fail-closed is the contract here too: the hook is the only push barrier
// under bypassPermissions, so unreadable or shapeless input blocks the call.
const hookCase = (name, input, expect) => {
  const result = spawnSync(process.execPath, [hook], { input, encoding: "utf8" });
  const stdout = (result.stdout ?? "").trim();
  if (expect.decision) {
    equal(result.status, 0, `${name}: exit status`);
    ok(stdout.includes('"permissionDecision":"deny"'), `${name}: deny decision JSON`);
  } else if (expect.block) {
    equal(result.status, 2, `${name}: must exit 2 (block)`);
  } else {
    equal(result.status, 0, `${name}: exit status`);
    equal(stdout, "", `${name}: must stay silent`);
  }
};

hookCase("push", '{"tool_name":"Bash","tool_input":{"command":"git push origin main"}}', { decision: true });
hookCase("chain", '{"tool_name":"Bash","tool_input":{"command":"git fetch && git push"}}', { decision: true });
hookCase("status", '{"tool_name":"Bash","tool_input":{"command":"git status"}}', {});
hookCase("stash", '{"tool_name":"Bash","tool_input":{"command":"git stash push -m wip"}}', {});
hookCase("garbage", '{"tool_name":"Bash","tool_in', { block: true });
hookCase("no command", '{"tool_name":"Bash","tool_input":{}}', { block: true });

// The deny reason must teach the model how to proceed.
const reason = JSON.parse(
  spawnSync(process.execPath, [hook], {
    input: '{"tool_name":"Bash","tool_input":{"command":"git push"}}',
    encoding: "utf8",
  }).stdout,
);
deepEqual(Object.keys(reason.hookSpecificOutput).sort(), [
  "hookEventName",
  "permissionDecision",
  "permissionDecisionReason",
]);
equal(reason.hookSpecificOutput.hookEventName, "PreToolUse");
ok(/unsandboxed/.test(reason.hookSpecificOutput.permissionDecisionReason));

console.log(`no-push: ${DENY.length + ALLOW.length} table cases + 6 hook cases OK`);
