{
  pkgs,
  pubkeys,
  config,
  lib,
  ...
}:
let
  sharedPackages = import ./shared-packages.nix pkgs;
  hasHybridSignatures = lib.versionAtLeast config.services.openssh.package.version "10.6";
  sshSignatures = lib.concatStringsSep "," (
    lib.optional hasHybridSignatures "ssh-mldsa44-ed25519"
    ++ [
      "ecdsa-sha2-nistp384"
      "rsa-sha2-512"
      "rsa-sha2-256"
    ]
  );
  pull_nix_config_script = ''
    git -C /home/kon/nixos_configs fetch origin main
    git -C /home/kon/nixos_configs rebase origin/main main || \
      git -C /home/kon/nixos_configs rebase --abort
  '';
in
{
  _module.args = {
    secrets = config.sops.secrets;
    globals = {
      # The home LAN's ULA prefix (skeletor is its internal name; mon is the
      # router). Exposed to every host's module via _module.args, so any host
      # that imports common.nix can use `skeletor_lan_ula` without extra wiring.
      skeletor_lan_ula = "fd42:6d6f:6e00";
    };
  };

  # Each host's post-quantum age key for sops, made on the host with `age-keygen -pq`.
  # On the root filesystem, since at boot, secrets are decrypted before other filesystems are mounted.
  sops.age.keyFile = "/var/lib/sops-nix/key.txt";
  # sops-nix would also use the SSH host key by default, but as an age key it can only be classic.
  sops.age.sshKeyPaths = [ ];

  # systemd-networkd instead of the legacy scripted backend (dhcpcd). Hosts'
  # networking.interfaces.* and networking.wireguard.interfaces.* translate
  # automatically, and it brings systemd-resolved along for DHCP/RA-learned DNS.
  networking.useNetworkd = true;
  # Servers: no rotating privacy addresses, so outgoing connections come from
  # a stable, predictable address.
  networking.tempAddresses = "disabled";
  # DHCPv6 client ID derived from the MAC (00:03:00:01:<mac>) instead of
  # networkd's default, which hashes /etc/machine-id. mon's static leases
  # (::cafe, ::bead) are keyed on it, and this one survives a reinstall and
  # can be computed before a host first boots.
  systemd.network.config.dhcpV6Config.DUIDType = "link-layer";

  nix = {
    gc = {
      automatic = true;
      options = "--delete-older-than 21d";
    };
    extraOptions = ''
      experimental-features = nix-command flakes
    '';
  };

  # Builds from this repo on GitHub, so versions are pinned by flake.lock and
  # the upgrade doesn't depend on the local checkout. Hourly, so a security fix
  # waits at most that long once it's in flake.lock.
  system.autoUpgrade = {
    enable = true;
    dates = "*:40";
    flake = "github:golddranks/nixos_configs/main#${config.networking.hostName}";
    # --upgrade only refreshes root's channels, which flake builds don't use.
    upgrade = false;
  };
  # A run is skipped unless main has moved, or the running system isn't the one
  # the last upgrade switched to (e.g. after rebuild_local.sh). An unchanged
  # hour then costs one git ls-remote, not an evaluation - and on bead, not a
  # llama-cpp restart. Exit 1 skips the unit cleanly; 255 fails it, so an
  # unreachable GitHub still shows up as a failed upgrade. This relies on the
  # autoUpgrade module passing --refresh, so the build sees the same main.
  systemd.services.nixos-upgrade.serviceConfig = {
    StateDirectory = "nixos-upgrade";
    ExecCondition = pkgs.writeShellScript "nixos-upgrade-changed" ''
      rev=$(${pkgs.git}/bin/git ls-remote https://github.com/golddranks/nixos_configs refs/heads/main | cut -f1)
      [ -n "$rev" ] || exit 255
      echo "$rev" > /var/lib/nixos-upgrade/pending
      [ "$rev $(readlink /run/current-system)" != "$(cat /var/lib/nixos-upgrade/done 2>/dev/null)" ] || exit 1
    '';
    # Only after a successful switch. If a commit lands between the check and
    # the build, the newer one gets built and the older recorded; the next run
    # then just goes ahead once more.
    ExecStartPost = pkgs.writeShellScript "nixos-upgrade-done" ''
      echo "$(cat /var/lib/nixos-upgrade/pending) $(readlink /run/current-system)" > /var/lib/nixos-upgrade/done
    '';
  };

  # A new kernel only takes effect after a reboot.
  # The problem with NixOS's built-in autoUpgrade.allowReboot:
  # outside its window it holds back the whole upgrade, not just the kernel,
  # which is why auto-reboot is re-implemented here.
  # The time avoids GC (03:15) and the upgrade (:40).
  systemd.services.reboot-for-kernel = {
    serviceConfig.Type = "oneshot";
    script = ''
      booted=$(readlink /run/booted-system/{initrd,kernel,kernel-modules})
      default=$(readlink /nix/var/nix/profiles/system/{initrd,kernel,kernel-modules})
      [ "$booted" != "$default" ] || exit 0
      echo "Rebooting: booted kernel differs from the default boot entry's."
      systemctl reboot
    '';
  };
  systemd.timers.reboot-for-kernel = {
    wantedBy = [ "timers.target" ];
    timerConfig.OnCalendar = "05:00";
  };

  security.sudo.extraConfig = ''
    Defaults        timestamp_timeout=45
  '';

  # The zone they're used from, not where they are (hato is in Helsinki).
  # Local-time timers (autoUpgrade, pull_nix_config, nix-gc) then fire at the
  # same moment on every host, and logs read alike.
  time.timeZone = "Asia/Tokyo";

  i18n.defaultLocale = "en_DK.UTF-8";
  console.font = "Lat2-Terminus16";
  console.keyMap = "us";

  services.openssh.enable = true;
  services.openssh.settings.PasswordAuthentication = false;
  services.openssh.settings.KbdInteractiveAuthentication = false;
  services.openssh.settings.PermitRootLogin = "no";
  # Hybrid-only key exchange: classic curve25519 is refused, not just deprioritised.
  # Clients without ML-KEM fail the handshake instead of falling back.
  # sntrup761 is a second hybrid, for clients older than OpenSSH 9.9;
  # the @openssh.com spelling is what pre-9.8 clients know it by.
  services.openssh.settings.KexAlgorithms = [
    "mlkem768x25519-sha256"
    "sntrup761x25519-sha512"
    "sntrup761x25519-sha512@openssh.com"
  ];
  # mon's probes pin this RSA key and authenticate with ghost's RSA key.
  # Use a distinct P-384 filename so an existing P-256 key cannot be reused.
  services.openssh.hostKeys = [
    {
      type = "rsa";
      bits = 4096;
      path = "/etc/ssh/ssh_host_rsa_key";
    }
    {
      type = "ecdsa";
      bits = 384;
      path = "/etc/ssh/ssh_host_ecdsa_p384_key";
    }
  ]
  ++ lib.optional hasHybridSignatures {
    type = "mldsa44-ed25519";
    path = "/etc/ssh/ssh_host_mldsa44_ed25519_key";
  };
  services.openssh.settings.HostKeyAlgorithms = sshSignatures;
  services.openssh.settings.PubkeyAcceptedAlgorithms = sshSignatures;

  users.users = {
    kon = {
      isNormalUser = true;
      description = "Pyry Kontio";
      extraGroups = [ "wheel" ];
      packages = sharedPackages.personal;
      # Declarative source of truth for kon's SSH access, pulled from the
      # pubkeys repo (the `pubkeys` flake input). NixOS still also honors
      # ~/.ssh/authorized_keys by default (AuthorizedKeysFile includes
      # %h/.ssh/...), so keys can be bootstrapped before this repo is ever
      # cloned onto a host.
      openssh.authorizedKeys.keyFiles = [
        (
          if builtins.pathExists "${pubkeys}/users/kon@kage" then
            "${pubkeys}/users/kon@kage"
          else
            "${pubkeys}/authorized_keys_strict"
        )
      ];
    };
    ghost = {
      isSystemUser = true;
      group = "nogroup";
      shell = pkgs.bash;
      openssh.authorizedKeys.keyFiles = lib.optional (builtins.pathExists "${pubkeys}/users/ghost@mon") "${pubkeys}/users/ghost@mon";
      # Older pubkeys pins predate the per-user files.
      openssh.authorizedKeys.keys =
        lib.optional (!(builtins.pathExists "${pubkeys}/users/ghost@mon"))
          "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAACAQDDr6926xQweXlWM/jt/GIzQC+Ra0+heEchrWurldYg9pZafUlvmo7YjoyKgrJ6ihN5itOn1o7DuE5itM7+fauKK4rqugRATQt70uY6hTZq6/5GDU67r+MThKZTopFXeQFC7Uk2xRCdup0tELLBz8dWlMCaLTnJw5BnvoBB83Gzpstl4q0o+Qm4cAjhWc34JPTsgbTSvtAHglRb3O5KYGUNeKWw8Lk5pB+nhRaRq/cX6MF1Q0RIxVOEIvgvMETpF76yclHfnbgIJH3rxT+EPm8MnxyIiUojSELEVDLMxLCN4XYyQ0yOkuljxcHbUmBFY8dJ5/nVHAy6lZdZZAuGOB7tDX2sXfy0hURdMhKBj8hCbuPWUZpABa42INGKaF2zQNpSj48233GE614ulZVKA46vbAVyfesv3Uwpf9sg+9w486aRIvfctfFnepmkaB4mt3bDdwlfk0l9NoWjKovcG+Xn2qtrKCsradFrdgyysp8zI9QspWwjhLiNRcxHph3PMNH8UT+TZfyUiehZ7m09LcqDhyC8aSt8bWmkmWWCYCRi1S4TUxjgZVyWMmgqMBVYKNBtwylATPyeyyeIIJQVmcZ6M7zGz5dmgmdisOlaNhxL9vM+HWqp1raz/H2UH48iW9Ra3ATewvbl0egqbk/sdSCtlgAIpjov1C98ZhUl+j2AGQ== ghost@mon";
      # A probe logs in every 10 minutes, and each session started and stopped
      # a user manager. A nixos switch that landed on a shutdown failed with
      # status 4. Lingering keeps the manager running instead.
      linger = true;
    };
  };

  services.fail2ban.enable = true;

  programs.gnupg.agent = {
    enable = true;
    enableSSHSupport = true;
  };

  systemd.services.pull_nix_config = {
    path = [
      pkgs.git
      pkgs.openssh
    ];
    serviceConfig.User = "kon";
    script = pull_nix_config_script;
  };
  systemd.timers.pull_nix_config = {
    wantedBy = [ "timers.target" ];
    timerConfig.OnCalendar = "*-*-* 4:17";
    timerConfig.Unit = "pull_nix_config.service";
  };

  # For administering the host, root included:
  # shared-packages.nix's base and the server-only tools below.
  environment.systemPackages =
    sharedPackages.base
    ++ (with pkgs; [
      lsof
      pciutils
      dig
      tcpdump
      inetutils
      smartmontools
    ]);

  security.acme.acceptTerms = true;
  security.acme.defaults.email = "pyry.kontio@drasa.eu";
  security.acme.defaults.keyType = "ec384";

}
