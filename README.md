# NixOS Configuration

Personal, declarative NixOS configuration for several machines, built with
flakes and home-manager.

![GNOME desktop](./img/screen-demo.png)

## Quick start

```bash
git clone <repository-url> ~/nixos-config
cd ~/nixos-config
sudo nixos-rebuild switch --flake ~/nixos-config#<host>   # ghost | lapwar | dust
```

After the first build, `nixupgrade` rebuilds the current host (it uses
`hostname`). Validate changes with `nix flake check` (or `make check`).

> **Flakes only see tracked files.** `git add` any new file before building,
> or the build will act as if it does not exist.

## Machines

| Host       | User     | Role                                  | Built from      | Disko |
|------------|----------|---------------------------------------|-----------------|:-----:|
| **ghost**  | `damyr`  | Personal test                      | `hosts/ghost/`  |       |
| **dust**   | `damyr`  | Main personal machine            | `hosts/dust/`   |   ✓   |
| **lapwar** | `thomas` | Work laptop (Waays), adds `modules/pro` | `hosts/waays/` |   ✓   |

`lapwar` is built from `hosts/waays/`: the directory name and the flake
attribute differ.

## Flake inputs

| Input              | Source                         | Used by                                   |
|--------------------|--------------------------------|-------------------------------------------|
| `nixpkgs`          | `nixos-unstable`               | all hosts                                 |
| `nixpkgs-unstable` | `nixos-unstable`               | passed to modules as `pkgs-unstable`      |
| `home-manager`     | nix-community (follows nixpkgs) | all hosts                                 |
| `disko`            | nix-community (follows nixpkgs) | `dust`, `lapwar`                         |
| `sofka`            | upstream flake + overlay       | all hosts (`pkgs.sofka`)                  |
| `waays-cli`        | private, `git.waays.fr` (SSH)  | `lapwar` only (`pkgs.waays-cli`)          |

Local overlays live in `overlays/`. `pi-coding-agent.nix` patches a nixpkgs
packaging bug (missing `@earendil-works/pi-schema`); drop it once nixpkgs is
fixed.

## Layout

```
.
├── flake.nix              # Inputs, overlays, the three hosts
├── flake.lock             # Shared by every host
├── Makefile               # check / update / build / clean
├── AGENTS.md              # Non-obvious gotchas (read before big changes)
├── overlays/              # Local package fixes
├── hosts/<host>/          # configuration.nix, hardware-configuration.nix, disko.nix
└── modules/
    ├── core/              # System: user, packages, git, security, services, system
    ├── desktop/           # GNOME (hyprland.nix present, not imported)
    ├── home/              # home-manager
    │   ├── home.nix       # zsh, starship, aliases, user packages (imported per host)
    │   ├── agents/        # rtk + nono sandbox builder (mk-box.nix)
    │   │   ├── claude/    # Claude Code, status line, claude-box
    │   │   └── pi/        # Pi: settings, bash policy, pi-box, theme, extensions
    │   ├── k9s.nix, kitty.nix, neovim.nix
    │   └── zellij/
    └── pro/               # lapwar only: work packages, git identity, ssh
```

`modules/home/default.nix` (kitty, home-manager settings) is a NixOS module;
`modules/home/home.nix` is the home-manager user module, imported per host in
`flake.nix`.

## What you get

**System** (`modules/core`, `modules/desktop`)
- GNOME with extensions (Vitals, Blur my Shell, Pop Shell…), Marble/Catppuccin themes
- Zsh for the user, passwordless `sudo` for `wheel`
- NetworkManager, systemd-resolved (Quad9 + Cloudflare), Tailscale, OpenVPN
- Hardening: AppArmor, ClamAV daemon + updater, sysctl network hardening (ICMP echo ignored)
- Podman (`docker` compat), libvirtd / virt-manager, smart-card GPG (pcscd)
- Locale `en_US.UTF-8` with French formats, `fr` AZERTY keymap, Europe/Paris

**User environment** (`modules/home`)
- Zsh + starship, autosuggestions, syntax highlighting, direnv + nix-direnv
- Kitty (One Light–style theme), Zellij, Neovim
- DevOps: kubectl/kubecolor/kubectx, k9s, sofka, flux, helm, terraform/opentofu/terragrunt, packer
- Languages: Python, Go, Ruby, PHP (+ yarn)
- Containers: podman, podman-compose, buildah, dive
- Security: `pass` with `pass-otp`, sops, git-crypt, `nono` sandbox
- AI agents: Claude Code, Pi, `rtk` (see below)

**Work laptop only** (`modules/pro`, `lapwar`)
- `waays-cli`, Mattermost, 1Password, Framework tools, glab
- AWS (`awscli2`, `aws-vault`), Google Cloud SDK (+ GKE auth), velero, vcluster, ansible
- `openvpn3`, `psql`

## AI coding agents

Configured in `modules/home/agents/`.

- **Claude Code**: `~/.claude/settings.json` stays runtime-managed; each rebuild
  only resets its `statusLine` key (one-line `statusline.mjs`). `rtk init -g`
  installs the rtk hook.
- **Pi**: fully declared through home-manager. `~/.pi/agent/settings.json` is a
  store symlink, so `pi config` / `/settings` cannot persist changes: edit
  `modules/home/agents/pi/default.nix` instead. Pi packages are pinned; bump the
  version and rebuild to update.
- **`claude-box` / `pi-box`**: run the agent under nono
  from a project directory. Writes are limited to the project and the agent's
  own state; all egress goes through nono's filtering proxy, except
  loopback (every port is open); Unix sockets
  (D-Bus, systemd, Podman, libvirt, SSH/GPG agents) are blocked. Plain `claude` and
  `pi` stay unsandboxed. Per-invocation extras (no rebuild needed):

  | Variable suffix   | Effect                                   |
  |-------------------|------------------------------------------|
  | `_ALLOW_DOMAINS`  | extra proxy egress hosts                 |
  | `_CONNECT_PORTS`  | raw-TCP dial ports                       |
  | `_OPEN_PORTS`     | loopback connect + bind (already open)   |
  | `_LISTEN_PORTS`   | bind only (already open)                 |
  | `_UPSTREAM_PROXY` | chain egress through an upstream proxy   |

  Prefix with `CLAUDE_BOX` or `PI_BOX`, e.g. `PI_BOX_CONNECT_PORTS=5432 pi-box`.

See `AGENTS.md` for the full set of rules (what is runtime-managed, what not to
reinstall, why Zellij's socket is never granted).

## Git configuration

Set system-wide in `modules/core/packages.nix`: `nvim` as editor, `pull.rebase`,
`fetch.prune`, `push.autoSetupRemote`, aliases `lg` (graph log) and `am`
(amend, no edit). `gpg.format = ssh`, but commit and tag signing are off.

**Per-remote identity**, chosen via `includeIf "hasconfig:remote.*.url:…"`:

| Remote          | Identity |
|-----------------|----------|
| `github.com`    | DamyR    |
| `git.waays.fr`  | tw       |
| none matches    | DamyR on `ghost`/`dust`, tw on `lapwar` (`modules/pro/git.nix`) |

> **Do not** set the default identity with an inline `[user]` section. NixOS's
> `programs.git` renders sections alphabetically, so `[user]` would land after
> the `[includeIf]` blocks and override them (Git is last-value-wins). Always
> use `include.path`.

## Common changes

| To change…                    | Edit                                              |
|-------------------------------|---------------------------------------------------|
| System packages               | `modules/core/packages.nix` → `environment.systemPackages` |
| User packages                 | `modules/home/home.nix` → `home.packages`         |
| Work-only packages            | `modules/pro/packages.nix`                        |
| Shell aliases / env vars      | `modules/home/home.nix` → `shellAliases` / `sessionVariables` |
| Terminal theme                | `modules/home/kitty.nix`                          |
| GNOME extensions / themes     | `modules/desktop/gnome.nix`                       |
| Agent settings                | `modules/home/agents/{claude,pi}/`                |

Files such as `~/.zshrc`, `/etc/zshrc` or `~/.config/nvim/init.lua` are
generated: edit the `.nix` source and rebuild, never the file. Neovim's real
config is cloned at first login from
[DamyrFr/neovim-config](https://github.com/DamyrFr/neovim-config);
`modules/home/neovim.nix` only injects `require` calls.

### Switching to Hyprland

`modules/desktop/hyprland.nix` exists but is not active. Uncomment its import in
`modules/home/home.nix` (and adjust `modules/desktop/default.nix` if you want
GNOME gone).

### Adding a machine

1. Create `hosts/<name>/` with `configuration.nix` and
   `hardware-configuration.nix` (plus `disko.nix` for declarative partitioning).
2. Add it to `nixosConfigurations` in `flake.nix`, copying an existing host:

   ```nix
   <name> = nixpkgs.lib.nixosSystem {
     system = "x86_64-linux";
     specialArgs = {
       username = "<user>";
       hostname = "<name>";
       pkgs-unstable = import nixpkgs-unstable {
         system = "x86_64-linux";
         config.allowUnfree = true;
       };
     };
     modules = [
       overlays
       # proOverlays                   # work machines (needs waays-cli access)
       ./hosts/<name>/configuration.nix
       # ./hosts/<name>/disko.nix  disko.nixosModules.disko
       ./modules/core
       ./modules/desktop
       ./modules/home
       # ./modules/pro

       home-manager.nixosModules.home-manager
       {
         home-manager.useGlobalPkgs = true;
         home-manager.useUserPackages = true;
         home-manager.backupFileExtension = "backup";
         home-manager.extraSpecialArgs = { username = "<user>"; };
         home-manager.users.<user> = import ./modules/home/home.nix;
       }
     ];
   };
   ```

3. `git add` the new files, then `nix flake check` and build.

## Maintenance

| Task                 | Command                                                        |
|----------------------|----------------------------------------------------------------|
| Validate             | `make check` (`nix flake check`)                               |
| Update inputs        | `make nix-flake-update`, then commit `flake.lock`              |
| Rebuild current host | `nixupgrade`                                                   |
| Rollback             | `sudo nixos-rebuild switch --rollback`                         |
| List generations     | `sudo nix-env --list-generations --profile /nix/var/nix/profiles/system` |
| Manual GC            | `sudo nix-collect-garbage --delete-older-than 7d` (or `make nixos-clean` for everything) |

- **Updating inputs**: `waays-cli` is only reachable from `lapwar`. On other
  hosts, `make nix-flake-update` updates every input except it and keeps its
  locked revision. The lock is shared, so update deliberately and commit.
- **Auto-upgrade** runs daily against the committed `flake.lock`: it never
  updates the lock, commits or reboots.
- **Garbage collection** runs weekly and removes generations older than 7 days;
  systemd-boot keeps 5 entries.
- The `nixos-build-waays` Makefile target is stale (no `#waays` attribute); use
  `nixupgrade` or `nixos-rebuild … #lapwar`.

## Troubleshooting

- **File or option "missing" at build time**: the file is probably untracked.
  `git add` it.
- **Need more detail**:
  `sudo nixos-rebuild build --flake ~/nixos-config#<host> --show-trace`
- **Git permission errors in the repo** (after building as root):
  `sudo chown -R $USER:users ~/nixos-config/.git`
- **`EDITOR` is `nano` in systemd / non-zsh contexts**: home-manager only sets
  `EDITOR=nvim` in zsh. Set `environment.variables.EDITOR` in `modules/core/`
  to change it system-wide.

## Credits

[NixOS](https://nixos.org) ·
[Home Manager](https://github.com/nix-community/home-manager) ·
[Disko](https://github.com/nix-community/disko) ·
[Sofka](https://github.com/nklmilojevic/sofka)

Personal configuration: use at your own risk.
