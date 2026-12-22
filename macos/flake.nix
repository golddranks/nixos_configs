{
  description = "nix-darwin system flake";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-26.11";
    nixpkgs-unstable.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    nix-darwin = {
      url = "github:nix-darwin/nix-darwin/nix-darwin-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    pubkeys = {
      url = "github:golddranks/pubkeys";
      flake = false;
    };
  };

  outputs =
    {
      self,
      nix-darwin,
      nixpkgs-unstable,
      pubkeys,
      ...
    }:
    let
      # Exposes the unstable channel as pkgs.unstable.* so every package list
      # can live in configuration.nix regardless of channel.
      unstableOverlay = final: prev: {
        unstable = import nixpkgs-unstable {
          inherit (prev.stdenv.hostPlatform) system;
          config.allowUnfree = true;
        };
      };
      # Everything that isn't host-specific.
      commonModules = [
        ./configuration.nix
        {
          nixpkgs.overlays = [ unstableOverlay ];
          system.configurationRevision = self.rev or self.dirtyRev or null;
          _module.args.pubkeys = pubkeys;
        }
      ];
    in
    {
      darwinConfigurations = {
        kage = nix-darwin.lib.darwinSystem {
          modules = commonModules ++ [
            {
              networking.hostName = "kage";
              system.primaryUser = "kon";
              # Declarative SSH access from the pubkeys repo. macOS sshd also
              # still honors ~/.ssh/authorized_keys (AuthorizedKeysFile),
              # so keys can be bootstrapped before this flake is applied.
              users.users.kon.openssh.authorizedKeys.keyFiles = [ "${pubkeys}/users/kon@kage" ];
              # P-384 only: 256-bit ECC is the weakened class here, and Apple's
              # OpenSSH spells the mldsa44 hybrid differently from the hosts'
              # 10.6, so it would never be negotiated.
              services.openssh.hostKeys = [
                {
                  type = "ecdsa";
                  bits = 384;
                  path = "/etc/ssh/ssh_host_ecdsa_p384_key";
                }
              ];
              services.openssh.extraConfig = "HostKeyAlgorithms ecdsa-sha2-nistp384";
            }
          ];
        };
      };
    };
}
