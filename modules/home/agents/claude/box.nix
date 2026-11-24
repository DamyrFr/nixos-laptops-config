# claude-box: Claude Code sandboxed under nono (see ../mk-box.nix).
{ pkgs, lib, ... }:

let
  box = import ../mk-box.nix { inherit pkgs lib; } {
    name = "claude";
    prefix = "CLAUDE_BOX";
    title = "Claude Code";
    # rtk_state: history database of the `rtk hook claude` PreToolUse hook.
    groups = [ "claude_cache_linux" "rtk_state" ];
    # ~/.claude.json sits in $HOME, so only the file itself is granted.
    grants = lib.concatStringsSep " " [
      ''--allow "$HOME/.claude"''
      ''--allow-file "$HOME/.claude.json"''
      ''--read "$HOME/.config/rtk"''
      ''--allow "$HOME/.npm"''
    ];
    # Private temp dir: nono grants /tmp write-only, and Claude Code reads its
    # files back. Grants need existing paths, hence the mkdir and touch.
    setup = ''
      export TMPDIR="$HOME/.claude/box-tmp"
      export CLAUDE_CODE_TMPDIR="$TMPDIR"
      mkdir -p "$TMPDIR" "$HOME/.npm" "$HOME/.config/rtk"
      [ -e "$HOME/.claude.json" ] || echo '{}' > "$HOME/.claude.json"
    '';
  };
in
{
  home.packages = [ box.launcher ];
  home.file.".config/nono/profiles/claude.json".source = box.profile;
}
