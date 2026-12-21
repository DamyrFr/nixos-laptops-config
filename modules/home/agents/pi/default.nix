# Pi coding agent: settings, packages, permissions, theme and extensions.
{ config, pkgs, lib, ... }:

let
  bash = import ./bash-policy.nix { inherit lib; };

  json = pkgs.formats.json { };

  # Matt Pocock's skills (github.com/mattpocock/skills), pinned. Bump `rev`
  # and `hash` to update.
  mattpocockSkills = pkgs.fetchFromGitHub {
    owner = "mattpocock";
    repo = "skills";
    rev = "9169c92c5e536f285f006f878095963b4afc675e";
    hash = "sha256-s94/7q35fb6EYrElqOZpOhc2SgxzG1WYgCCIiya75yM=";
  };

  # Secrets no agent tool may read or write (Pi path rules).
  secretPaths = map (p: "${config.home.homeDirectory}/${p}") [
    ".ssh/*"
    ".gnupg/*"
    ".password-store"
    ".password-store/*"
    ".aws/*"
    ".kube/*"
    ".config/gcloud/*"
    ".docker/config.json"
    ".pi/agent/auth.json"
    ".claude/.credentials.json"
  ];

  # Policy of npm:@gotgenes/pi-permission-system. Rules are last-match-wins and
  # Nix sorts keys, so "*" always lands before the specific rules. Never add a
  # fallback that sorts after them.
  # An invalid global config drops all these rules, so keep it schema-valid.
  #
  # Basic access and actions are allowed without prompting: inside pi-box nono
  # is the boundary, and plain pi has never had a sandbox to lean on. Only the
  # hard denies stay (secret paths below, sudo/force push/destructive infra
  # verbs in ./bash-policy.nix). `git push` stays an ask so ./box-authorizer.ts
  # can deny it in pi-box and plain pi still prompts.
  permissionConfig = {
    # ./box-authorizer.ts: under pi-box, approves every ask that reaches the
    # chain (nono confines the session) except git push, which it denies;
    # defers in plain pi. The package's delegation envelope cannot downgrade
    # allows, so the path/external_directory surfaces are allowed outright
    # here instead of asking.
    authorizerChain = [ "pi-box" ];
    # Paths named by read commands only consult the read rules.
    inherit (bash) commandEffects;
    permission = {
      # Unknown tools/MCP: ask (auto-approved in pi-box, prompts in plain pi).
      "*" = "ask";
      # Read-only tools.
      read = "allow";
      grep = "allow";
      find = "allow";
      ls = "allow";
      tool_search = "allow";
      # File mutations are governed by the path rules below.
      write = "allow";
      edit = "allow";
      # Web search and page/GitHub fetches (pi-web-access).
      web_search = "allow";
      fetch_content = "allow";
      get_search_content = "allow";
      source_check = "allow";
      # Asking the user something is not a mutation (pi-goal-x).
      goal_question = "allow";
      goal_questionnaire = "allow";
      # Same for pi-ask-user.
      ask_user = "allow";
      # codemode scripts can call every other tool, including MCP ones.
      codemode = "allow";
      # Applies to file tools and to paths named in bash commands. Everything
      # is allowed except the secret paths; only the hard denies remain.
      path = { "*" = "allow"; } // lib.genAttrs secretPaths (_: "deny");
      # Bare `path` expands to both directions; the explicit path_write entries
      # append after the sugar (last match wins), so the denies stay last.
      path_write = { "*" = "allow"; } // lib.genAttrs secretPaths (_: "deny");
      # Loading/reading skills is not a mutation.
      skill."*" = "allow";
      # Paths outside the session cwd are allowed (nono confines pi-box).
      external_directory = "allow";
      # Command gate (./bash-policy.nix): allow by default, deny list, push ask.
      bash = bash.policy;
    };
  };
in
{
  imports = [ ./box.nix ];

  assertions = [
    {
      assertion = bash.failures == [ ];
      message = "agent bash policy tests failed:\n" + lib.concatStringsSep "\n" bash.failures;
    }
  ];

  # Pi coding agent (home-manager module). settings.json is a read-only
  # store symlink, so `pi install` / `pi config` / `/settings` cannot persist:
  # edit here. `packages` are pinned; bump a version and rebuild to update.
  programs.pi-coding-agent = {
    enable = true;
    # npm for Pi package installs (pi's wrapper has no node toolchain).
    extraPackages = [ pkgs.nodejs ];
    settings = {
      "$schema" = "https://pi.dev/schemas/settings.schema.json";

      defaultProvider = "openrouter";
      defaultModel = "deepseek/deepseek-v4.1-flash-1214";
      enabledModels = [
        "openrouter/deepseek/deepseek-v4.1-flash-1214"
        "openrouter/z-ai/glm-5.3"
        "openrouter/anthropic/claude-opus-5.5"
        "openrouter/mistralai/mistral-5-flash"
      ];
      showCacheMissNotices = true;

      defaultProjectTrust = "ask";
      enableInstallTelemetry = false;

      theme = "tokyonight-day";
      quietStartup = "header";
      collapseChangelog = true;
      terminal.showTerminalProgress = true;

      # Per-agent model overrides for pi-subagents.
      subagents = {
        agentOverrides = {
          reviewer = {
            model = "openrouter/anthropic/claude-sonnet-5.5";
            thinking = "high";
          };
          oracle = {
            model = "openrouter/anthropic/claude-opus-5.5";
            thinking = "medium";
          };
          scout = {
            model = "openrouter/deepseek/deepseek-v4-flash";
            thinking = "low";
          };
          verifier = {
            model = "openrouter/deepseek/deepseek-v4-pro";
            thinking = "low";
          };
        };
        maxThinking = "xhigh";
        modelScope = {
          enforce = true;
          allow = [
            "inherit"
            "openrouter/anthropic/*"
            "openrouter/z-ai/*"
            "openrouter/deepseek/*"
          ];
        };
      };

      packages = [
        # Pi-native RTK rewriter; replaces `rtk init --agent pi`.
        "npm:pi-rtk-optimizer@0.9.0"
        "npm:@gotgenes/pi-permission-system@42.0.0"
        "npm:pi-subagents@0.79.1"
        "npm:pi-web-access@0.42.0"
        "npm:pi-goal-x@0.32.3"
        "npm:pi-btw@0.8.0"
        "npm:context-mode@1.0.169"
        # Desktop notification (OSC 777/99/9) when the agent finishes.
        "npm:pi-notify@1.4.0"
        # Agent loop extension: /loop goal, /loop passes, /loop pipeline.
        "npm:pi-agent-loop@0.1.1"
        # Interactive `ask_user` tool (select, multi-select, freeform).
        "npm:pi-ask-user@0.17.2"
      ];
    };
  };

  # Updates installed `packages` in ~/.pi/agent/npm/ but does not install newly
  # declared ones: plain `pi` does that at startup, pi-box cannot. Needs
  # network, so never let it fail an activation.
  home.activation.piPackages = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    $DRY_RUN_CMD env PATH="${pkgs.nodejs}/bin:$PATH" \
      ${pkgs.pi-coding-agent}/bin/pi update --extensions || true
  '';

  home.file = {
    ".pi/agent/extensions/pi-permission-system/config.json".source =
      json.generate "pi-permission-system-config.json" permissionConfig;

    # White/clean theme matching the neovim colorscheme (tokyonight-day). The
    # file name must equal the theme's `name` or pi will not hot-reload it.
    ".pi/agent/themes/tokyonight-day.json".source = ./tokyonight-day.json;

    # Custom footer + themed prompt editor (/footer toggles it).
    ".pi/agent/extensions/status-footer.ts".source = ./status-footer.ts;

    # Under pi-box, approves every ask except git push (see ./box-authorizer.ts).
    ".pi/agent/extensions/box-authorizer.ts".source = ./box-authorizer.ts;

    # The git push check ./box-authorizer.ts imports, shared with claude-box
    # (../no-push.mjs). In ~/.pi/agent/lib, outside extension auto-discovery,
    # so pi never loads it as an extension.
    ".pi/agent/lib/no-push.mjs".source = ../no-push.mjs;

    # /skill:grill-me: interview that stress-tests a plan. It only loads
    # `grilling`, which holds the actual instructions, so both are needed.
    ".pi/agent/skills/grill-me".source = "${mattpocockSkills}/skills/productivity/grill-me";
    ".pi/agent/skills/grilling".source = "${mattpocockSkills}/skills/productivity/grilling";
  };
}
