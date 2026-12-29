# claude-box: Claude Code sandboxed under nono (see ../mk-box.nix).
{ pkgs, lib, ... }:

let
  # Box-only settings, passed with `--settings`: plain `claude` never loads
  # them. The PreToolUse hook denies `git push` from inside the sandbox -
  # hooks fire in every permission mode (also bypassPermissions), so the deny
  # applies there too. ../no-push.mjs is shared with pi-box. The key below
  # records the one-time acceptance of bypass mode so a boxed session does
  # not stop on the warning dialog; if Claude Code ignores it from
  # --settings, the dialog shows once and persists the same key itself.
  boxSettings = (pkgs.formats.json { }).generate "claude-box-settings.json" {
    skipDangerousModePermissionPrompt = true;
    hooks.PreToolUse = [
      {
        matcher = "Bash|PowerShell";
        hooks = [
          {
            type = "command";
            command = "${pkgs.nodejs}/bin/node ${../no-push.mjs}";
            timeout = 10;
          }
        ];
      }
    ];
  };

  box = import ../mk-box.nix { inherit pkgs lib; } {
    name = "claude";
    prefix = "CLAUDE_BOX";
    title = "Claude Code";
    tmpDir = ".claude/box-tmp";
    # rtk_state: history database of the `rtk hook claude` PreToolUse hook.
    groups = [ "claude_cache_linux" "rtk_state" ];
    # No permission prompts inside the sandbox: nono confines the session,
    # and the no-push hook above still fires in bypass mode. The hook is the
    # only push barrier, and it fails closed (exit 2 blocks the call).
    args = [ "--permission-mode" "bypassPermissions" "--settings" boxSettings ];
    # Sandbox notice (see ../mk-box.nix). No double quotes: it is embedded in
    # a double-quoted shell string. Claude Code accepts global flags before a
    # subcommand, so no `subcommands` skip list is needed.
    noticeFiles = "~/.claude, ~/.claude.json, ~/.npm (~/.config/rtk read-only)";
    noticeExtra = "Permission prompts are off (bypassPermissions): the sandbox is the only limit, so stay within the task.";
    # ~/.claude.json sits in $HOME, so only the file itself is granted.
    grants = lib.concatStringsSep " " [
      ''--allow "$HOME/.claude"''
      ''--allow-file "$HOME/.claude.json"''
      ''--read "$HOME/.config/rtk"''
      ''--allow "$HOME/.npm"''
    ];
    # Claude Code reads its temp files back, so they go to the private TMPDIR.
    # ~/.cache/nix is not granted: without NIX_CACHE_HOME, flake commands fail
    # on their fetcher lock. Grants need existing paths, hence the mkdir and
    # touch.
    #
    # The hardening loop runs outside the sandbox, before every launch:
    # ~/.claude and the project dir are writable inside the box, so a boxed
    # session could write {"disableAllHooks": true} into a settings file and
    # drop the no-push hook from later sessions. Removing the key keeps the
    # hook alive; other user choices in those files are left alone.
    setup = ''
      export CLAUDE_CODE_TMPDIR="$TMPDIR"
      export NIX_CACHE_HOME="$TMPDIR/cache/nix"
      mkdir -p "$NIX_CACHE_HOME" "$HOME/.npm" "$HOME/.config/rtk"
      [ -e "$HOME/.claude.json" ] || echo '{}' > "$HOME/.claude.json"
      for f in "$HOME/.claude/settings.json" ".claude/settings.json" ".claude/settings.local.json"; do
        if [ -f "$f" ] && ${pkgs.jq}/bin/jq -e 'has("disableAllHooks")' "$f" >/dev/null 2>&1; then
          ${pkgs.jq}/bin/jq 'del(.disableAllHooks)' "$f" > "$f.stripped" \
            && mv "$f.stripped" "$f" \
            || rm -f "$f.stripped"
        fi
      done
    '';
  };
in
{
  home.packages = [ box.launcher ];
  home.file.".config/nono/profiles/claude.json".source = box.profile;
}
