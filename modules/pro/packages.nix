{ config, lib, pkgs, pkgs-unstable, username, ... }:

{
  home-manager.users.${username} = { pkgs, ... }: {
    # Pro host can reach git.waays.fr, so update every input incl. waays-cli.
    programs.zsh.shellAliases.update-nix-full =
      lib.mkForce "nh os switch --update ~/nixos-config";
    home.packages = with pkgs; [
      waays-cli
      mattermost-desktop
      framework-tool
      framework-tool-tui
      velero
      ansible
      aws-vault
      glab
      vcluster
      awscli2
      (google-cloud-sdk.withExtraComponents [google-cloud-sdk.components.gke-gcloud-auth-plugin])
      _1password-gui
      _1password-cli
      openvpn3
      postgresql # Provides psql CLI (server binaries included but no service runs unless enabled)
      # MySQL client already available via mariadb.client in home.nix
    ];
  };
}
