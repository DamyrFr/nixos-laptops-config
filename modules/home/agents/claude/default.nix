# Claude Code, with the rtk hook and a one-line status line.
{ pkgs, lib, ... }:

let
  statusline = pkgs.writeShellScriptBin "claude-statusline" ''
    export PATH="${pkgs.git}/bin:$PATH"
    exec ${pkgs.nodejs}/bin/node ${./statusline.mjs}
  '';

  # Merged into ~/.claude/settings.json. A command name rather than a store
  # path, so the setting does not change on every rebuild.
  managedSettings = (pkgs.formats.json { }).generate "claude-settings.json" {
    statusLine = {
      type = "command";
      command = "claude-statusline";
    };
    # The bypass-mode acceptance (skipDangerousModePermissionPrompt) is NOT
    # here: it lives in the claude-box --settings file (./box.nix), so plain
    # claude keeps its own warning dialog.
  };
in
{
  imports = [ ./box.nix ];

  home.packages = [
    pkgs.claude-code
    statusline
  ];

  home.activation.rtkInit = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    $DRY_RUN_CMD ${pkgs.rtk}/bin/rtk init -g
  '';

  # settings.json stays runtime-managed (/config, /model, plugins write to it),
  # so only the statusLine key is set. An unreadable file is left untouched.
  home.activation.claudeSettings = lib.hm.dag.entryAfter [ "rtkInit" ] ''
    settings="$HOME/.claude/settings.json"
    if [ ! -e "$settings" ]; then
      $DRY_RUN_CMD mkdir -p "$HOME/.claude"
      $DRY_RUN_CMD ${pkgs.coreutils}/bin/install -m 600 ${managedSettings} "$settings"
    elif merged="$(${pkgs.jq}/bin/jq --slurpfile managed ${managedSettings} '. * $managed[0]' "$settings")" && [ -n "$merged" ]; then
      if [ "$merged" != "$(cat "$settings")" ]; then
        [ -n "''${DRY_RUN_CMD:-}" ] || printf '%s\n' "$merged" > "$settings"
      fi
    else
      echo "claude: $settings is not valid JSON, managed settings not merged" >&2
    fi
  '';
}
