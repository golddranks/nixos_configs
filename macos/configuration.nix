{
  config,
  pkgs,
  pubkeys,
  ...
}:
let
  sharedPackages = import ../shared-packages.nix pkgs;
  signingKey = builtins.replaceStrings [ "\n" ] [ "" ] (
    builtins.readFile "${pubkeys}/users/kon@kage"
  );
  gitconfig = pkgs.writeText "gitconfig" (
    builtins.replaceStrings [ "@SIGNING_KEY@" ] [ "key::${signingKey}" ] (builtins.readFile ./gitconfig)
  );
in
{
  imports = [
    ./input-sources.nix
    ./wireguard.nix
  ];

  # Everything goes in kon's profile here, shared-packages.nix's base included,
  # plus the Mac-only tools below.
  users.users.kon.packages =
    sharedPackages.base
    ++ sharedPackages.personal
    ++ (with pkgs; [
      nixd
      nil
      nixfmt
      ripgrep-all
      nkf
      coreutils
      eza
      nushell
      shellcheck
      tokei
      uv
      rustup
      gh
      librsvg
      sops
      bitwarden-cli
      # From the unstable channel (see the overlay in flake.nix).
      unstable.cargo-tarpaulin
      unstable.cargo-fuzz
      unstable.llama-cpp
      unstable.claude-code
    ]);

  nixpkgs.config.allowUnfree = true;
  nixpkgs.hostPlatform = "aarch64-darwin";
  nix.enable = false;

  # GUI app: nix-darwin links apps from the system profile into
  # /Applications/Nix Apps. The terminfo output makes TERM=xterm-ghostty work.
  environment.systemPackages = [ pkgs.ghostty-bin ];
  environment.enableAllTerminfo = true;
  security.pam.services.sudo_local.touchIdAuth = true;

  # macOS starts ssh-agent empty at every login. git's SSH signing doesn't
  # respect config's AddKeysToAgent, so load the keychain manually.
  launchd.agents.ssh-add = {
    script = ''
      output=$(/usr/bin/ssh-add --apple-load-keychain 2>&1) && status=0 || status=$?
      /usr/bin/logger -t org.nixos.ssh-add "Keychain load exited $status: $output"
      exit "$status"
    '';
    serviceConfig.RunAtLoad = true;
  };

  # pull_nix_config from common.nix, as a user agent so it runs as kon
  # (nix-darwin loads launchd.agents as root). Only on main: this checkout is
  # worked in, and `rebase origin/main main || rebase --abort` would switch
  # branches or abort a rebase in progress.
  launchd.user.agents.pull_nix_config = {
    # Apple's ssh, as in a shell.
    path = [
      pkgs.git
      "/usr/bin"
    ];
    script = ''
      cd /Users/kon/infra/nixos_configs || exit
      git fetch origin main
      [ "$(git branch --show-current)" = main ] || exit 0
      git rebase --no-autostash origin/main || git rebase --abort
    '';
    serviceConfig.StartCalendarInterval = [
      {
        Hour = 4;
        Minute = 17;
      }
    ];
  };

  # Notifies when the running nixpkgs is older than its newest release published
  # 7+ days ago, when a newer NixOS release is out, when this one is within the
  # end-of-life lead or past it, and when
  # Determinate Nix is older than its newest release.
  # The week batches nixpkgs updates; Determinate Nix needs no batching.
  # nixpkgs publishes by nixos-channel-bot pushing the channel's branch,
  # so its push times are publication times.
  # Determinate Nix is outside nix-darwin (nix.enable).
  launchd.user.agents.should_rebuild = {
    path = [ pkgs.jq ];
    script = "/bin/sh ${./should-rebuild.sh} ${config.system.nixpkgsRelease}";
    serviceConfig.StartCalendarInterval = [
      {
        Hour = 12;
        Minute = 0;
      }
    ];
  };

  # Leading-space commands must not reach the shared history file.
  # Ghostty starts nu interactively; zsh stays the login shell so PATH is set.
  programs.zsh.interactiveShellInit = ''
    setopt HIST_IGNORE_SPACE
    export PATH="$HOME/bin:$PATH"
    if [ -z "$NU_STARTED" ]; then
      case "$TERM_PROGRAM:$TERM" in
      ghostty:* | *:xterm-ghostty) exec /etc/profiles/per-user/kon/bin/nu ;;
      esac
    fi
  '';
  environment.shellAliases.ls = "eza --group-directories-first --icons";

  # Ghostty, nushell and git read per-user config files; link them to the
  # copies in this repo so they follow the nix-darwin generation.
  system.activationScripts.postActivation.text = ''
    ghostty_dir=/Users/kon/.config/ghostty
    install -d -m 755 -o kon -g staff "$ghostty_dir"
    ln -sfn ${./ghostty-config} "$ghostty_dir/config.ghostty"
    nu_dir="/Users/kon/Library/Application Support/nushell"
    install -d -m 755 -o kon -g staff "$nu_dir"
    ln -sfn ${./nushell-config.nu} "$nu_dir/config.nu"
    ln -sfn ${gitconfig} /Users/kon/.gitconfig
  '';

  system = {
    stateVersion = 5;
    defaults = {
      CustomUserPreferences = {
        "com.apple.desktopservices".DSDontWriteNetworkStores = true;
      };
      finder = {
        AppleShowAllFiles = true;
        FXPreferredViewStyle = "Nlsv";
        AppleShowAllExtensions = true;
      };
      dock = {
        autohide = true;
        mru-spaces = false;
      };
      screencapture.location = "~/Pictures/screenshots";
      screensaver.askForPasswordDelay = 10;
    };
  };
}
