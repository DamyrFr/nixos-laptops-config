{ lib, pkgs, username, ... }:

# The `waays` MCP server (https://mcp.waays.fr) with SSO OAuth sign-in.
# Only deployed on lapwar via modules/pro (never ghost/dust).
#
# mcp.json stays a *runtime-managed* file: pi writes enable/exposure changes
# back to it and the OAuth flow pairs credentials with its content, so it must
# NOT become a home.file store symlink (read-only). Instead this activation
# merges the `waays` key into the existing file with jq (creating the file if
# missing) and leaves every other server entry (e.g. onyx) untouched.
# A rebuild re-asserts the `waays` entry; manual edits to *other* keys survive.
#
# NOTE: this file is evaluated at the *NixOS* level (imported by
# modules/pro/default.nix), so the outer `lib` is nixpkgs lib: it has no
# `lib.hm`. The submodule under home-manager.users.<name> is evaluated by
# home-manager's module system, whose `lib` carries `hm.dag` - take it from
# the inner function arguments, like any module imported through home.nix.
let
  # OAuth keys mirror Claude Code's format; `scopes` becomes `scope` in pi.
  waaysMcp = {
    url = "https://mcp.waays.fr/mcp";
    oauth = {
      clientId = "mcp";
      callbackPort = 8085;
      authServerMetadataUrl =
        "https://sso.waays.fr/realms/waays/.well-known/openid-configuration";
      scope = "openid profile email";
    };
  };
  # `entry=...` in the activation script.
  waaysMcpJson = builtins.toJSON waaysMcp;
in
{
  home-manager.users.${username} = { lib, pkgs, ... }: {
    home.activation.piMcpWaays = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      mcp_json="$HOME/.pi/agent/mcp.json"
      entry='${waaysMcpJson}'
      if [ ! -f "$mcp_json" ]; then
        $DRY_RUN_CMD echo '{"mcpServers":{}}' > "$mcp_json"
      fi
      tmp="$(mktemp)"
      $DRY_RUN_CMD ${lib.getExe pkgs.jq} --argjson entry "$entry" \
        '.mcpServers.waays = $entry' "$mcp_json" > "$tmp" \
        && $DRY_RUN_CMD mv "$tmp" "$mcp_json"
    '';
  };
}