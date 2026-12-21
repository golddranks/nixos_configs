{
  # -small passes a smaller test set, so it gets security fixes a day or more
  # before nixos-26.11 (nginx 1.30.7: 54 min vs 31 h after the commit). Packages
  # outside that set may not be in the binary cache yet, and get built locally.
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11-small";
  # The regular channel, fully built and cached before it advances. bead's
  # llama-cpp comes from here because -small can publish it before the aarch64
  # cache has it.
  inputs.nixpkgs-stable.url = "github:NixOS/nixpkgs/nixos-26.11";
  # cafe's vaultwarden tracks unstable; pinned via flake.lock instead of a
  # fetchTarball at eval time, so evals are reproducible.
  inputs.nixpkgs-unstable.url = "github:NixOS/nixpkgs/nixos-unstable";
  # SSH authorized keys, single source of truth (not a flake, just key files).
  inputs.pubkeys.url = "github:golddranks/pubkeys";
  inputs.pubkeys.flake = false;
  inputs.sops-nix.url = "github:Mic92/sops-nix";
  inputs.sops-nix.inputs.nixpkgs.follows = "nixpkgs";

  outputs =
    {
      nixpkgs,
      nixpkgs-stable,
      nixpkgs-unstable,
      pubkeys,
      sops-nix,
      ...
    }:
    let
      mkHost =
        { system, modules }:
        nixpkgs.lib.nixosSystem {
          inherit system;
          specialArgs = {
            inherit pubkeys;
            stablePkgs = nixpkgs-stable.legacyPackages.${system};
            unstablePkgs = nixpkgs-unstable.legacyPackages.${system};
          };
          modules = modules ++ [ sops-nix.nixosModules.sops ];
        };
    in
    {
      nixosConfigurations.cafe = mkHost {
        system = "x86_64-linux";
        modules = [ ./cafe/configuration.nix ];
      };
      nixosConfigurations.bead = mkHost {
        system = "aarch64-linux";
        modules = [ ./bead/configuration.nix ];
      };
      nixosConfigurations.hato = mkHost {
        system = "x86_64-linux";
        modules = [ ./hato/configuration.nix ];
      };
    };
}
