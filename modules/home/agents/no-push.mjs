/**
 * Shared "no `git push` out of the nono sandbox" check, used by both boxes:
 *
 *  - pi-box: imported by ~/.pi/agent/extensions/box-authorizer.ts (copied
 *    there as ~/.pi/agent/lib/no-push.mjs, outside extension auto-discovery),
 *    which denies git push asks raised by the permission gate.
 *  - claude-box: run directly by node as a Claude Code PreToolUse hook
 *    (`--settings` store file, modules/home/agents/claude/box.nix). When run
 *    as a script it reads the hook payload on stdin and prints a deny
 *    decision for a Bash command that pushes; the import in pi-box only
 *    takes the functions, the main guard below never fires there.
 *
 * Fail-closed is the safe direction inside a sandbox: whatever cannot be
 * proven push-free is denied. A token walk proves the common non-push
 * commands ("git log --grep push", "git stash push", "git commit -m
 * 'fix push'") and un-denies only those. Known residual gaps (documented in
 * AGENTS.md, inherent to text matching): pushes smuggled through scripts or
 * helper files, exotic shell spellings, and anything a remote MCP server or
 * helper does outside the process.
 */

// A command is a chain of units; approving an ask or a Bash call runs them
// all, so every unit is checked on its own. Backslash-newline continuations
// are spliced first so "git \<newline>push" cannot split into harmless units.
const CHAIN_SPLIT = /&&|\|\||;|\||\r|\n/;
const CONTINUATION = /\\\r?\n/g;

// Broad match: "git" as its own word, anything but a chain separator, then
// "push" as its own word (not glued into a longer word like "pushee").
// Catches "git push", "git -C x push", "rtk git push", "$(git push)",
// "sh -c 'git push'", "/nix/store/.../git push", "GIT_DIR=. git push".
const GIT_PUSH = /\bgit\b[^;&|]*\s+push(?![\w-])/;

// Global git options that take their value as the NEXT token (the attached
// --opt=value spelling is covered by the generic option skip below).
const VALUE_FLAGS = new Set([
  "-C", "-c", "--git-dir", "--work-tree", "--namespace", "--exec-path",
  "--super-prefix", "--config-env", "--attr-source",
]);

// Git subcommands (git 2.56 `git help -a`, minus the push family below) that
// never push to a remote. The walk proves a unit safe only by landing on one
// of these; anything unrecognized - an alias like "git p" for push, a helper
// command - stays denied. Help topics are not listed: nobody runs them.
const NON_PUSH_SUBCOMMANDS = new Set([
  "add", "am", "annotate", "apply", "archimport", "archive", "backfill",
  "bisect", "blame", "branch", "bugreport", "bundle", "cat-file",
  "check-attr", "check-ignore", "check-mailmap", "check-ref-format",
  "checkout", "checkout-index", "cherry", "cherry-pick", "clean", "clone",
  "column", "commit", "commit-graph", "commit-tree", "config",
  "count-objects", "credential", "credential-cache", "credential-store",
  "cvsexportcommit", "cvsimport", "describe", "diagnose", "diff",
  "diff-files", "diff-index", "diff-pairs", "difftool", "diff-tree",
  "fast-export", "fast-import", "fetch", "fetch-pack", "filter-branch",
  "fmt-merge-msg", "for-each-ref", "for-each-repo", "format-bundle",
  "format-chunk", "format-commit-graph", "format-index", "format-pack",
  "format-patch", "format-rev", "format-signature", "fsck", "gc",
  "get-tar-commit-id", "grep", "hash-object", "help", "history", "hook",
  "imap-send", "index-pack", "init", "interpret-trailers", "jump",
  "last-modified", "log", "ls-files", "ls-remote", "ls-tree",
  "mailinfo", "mailmap", "mailsplit", "maintenance", "merge", "merge-base",
  "merge-file", "merge-index", "merge-one-file", "mergetool", "merge-tree",
  "mktag", "mktree", "multi-pack-index", "mv", "name-rev", "notes",
  "pack-objects", "pack-redundant", "pack-refs", "patch-id", "prune",
  "prune-packed", "pull", "quiltimport", "range-diff", "read-tree", "rebase",
  "reflog", "replay", "remote", "repack", "replace", "request-pull", "rerere",
  "reset", "restore", "revert", "rev-list", "rev-parse", "rm", "scalar",
  "send-email", "shortlog", "show", "show-branch", "show-index", "show-ref",
  "sparse-checkout", "stash", "status", "stripspace", "submodule", "switch",
  "symbolic-ref", "tag", "unpack-file", "unpack-objects", "update-index",
  "update-ref", "update-server-info", "var", "verify-commit", "verify-pack",
  "verify-tag", "version", "whatchanged", "worktree", "write-tree",
]);


// Quote-like shell punctuation around the subcommand token: "git \"push\""
// must not dodge the sets.
const SHELL_PUNCT = /^[("'`]+|[)"'`]+$/g;

const isGitToken = (token) => token === "git" || token.endsWith("/git");

/** One chain unit: true when it pushes, or cannot be proven push-free. */
function isPushUnit(unit) {
  const broad = GIT_PUSH.test(unit);
  const tokens = unit.trim().split(/\s+/);
  const gitAt = tokens.findIndex(isGitToken);
  if (gitAt < 0) return broad; // subshells, quotes: judge on the text alone
  for (let i = gitAt + 1; i < tokens.length; ) {
    const token = tokens[i];
    if (VALUE_FLAGS.has(token)) {
      i += 2; // option plus its separate value
      continue;
    }
    if (/^--?[A-Za-z0-9]/.test(token) || /^\w+=/.test(token)) {
      i++; // option (attached value) or environment assignment
      continue;
    }
    // First positional token: the subcommand.
    const sub = token.replace(SHELL_PUNCT, "");
    if (NON_PUSH_SUBCOMMANDS.has(sub)) {
      // Proven subcommand, but the tail can still hide a push:
      // "git status $(git push)", "git rebase -x 'git push'",
      // "git config core.fsmonitor \"sh -c 'git push'\"".
      return GIT_PUSH.test(tokens.slice(i + 1).join(" "));
    }
    // "push" and its hidden-spelling family ("svn", "p4", "lfs",
    // "send-pack"), or anything unrecognized - an alias: "git -c
    // alias.p=push p", "git p" - : denied.
    return true;
  }
  return broad; // git with nothing but options: judge on the text alone
}

/** A whole command line (possibly a chain): true when any unit pushes. */
export function mentionsGitPush(command) {
  return String(command ?? "")
    .replace(CONTINUATION, " ")
    .split(CHAIN_SPLIT)
    .some(isPushUnit);
}

// --- Claude Code PreToolUse hook entry ---------------------------------
//
// Only when run directly by node (claude-box), never on the pi-box import:
// argv[1] is the pi binary there, not this file. Fails CLOSED: this hook is
// the only push barrier under bypassPermissions, so an unreadable payload or
// a missing command field blocks the call (exit 2 feeds stderr to the model)
// instead of letting it run.
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  let decision = null;
  let failure = null;
  try {
    const payload = JSON.parse(readFileSync(0, "utf8"));
    const command = payload?.tool_input?.command;
    if (typeof command === "string") {
      if (mentionsGitPush(command)) {
        decision = {
          hookSpecificOutput: {
            hookEventName: "PreToolUse",
            permissionDecision: "deny",
            permissionDecisionReason:
              "git push (or an unrecognizable git command) is not allowed inside claude-box; push from an unsandboxed session.",
          },
        };
      }
    } else {
      failure = "no tool_input.command in hook payload";
    }
  } catch (error) {
    failure = `unreadable hook payload: ${error?.message ?? error}`;
  }
  if (decision) {
    console.log(JSON.stringify(decision));
  } else if (failure) {
    console.error(`claude-box no-push hook: ${failure}`);
    process.exit(2);
  }
}
