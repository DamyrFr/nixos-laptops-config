check:
	nix flake check

# waays-cli is a private repo reachable only from lapwar: elsewhere,
# update every other input and keep its locked rev as is.
PRIVATE_INPUTS := waays-cli

nix-flake-update:
	@if [ "$$(hostname)" = lapwar ]; then \
		nix flake update; \
	else \
		nix flake update $$(jq -r '.nodes.root.inputs | keys[]' flake.lock \
			| grep -vxF $(addprefix -e ,$(PRIVATE_INPUTS))); \
	fi

nixos-build-ghost:
	sudo nixos-rebuild switch --flake ~/nixos-config#ghost

nixos-build-waays:
	sudo nixos-rebuild switch --flake ~/nixos-config#waays

nixos-clean:
	sudo nix-collect-garbage -d
