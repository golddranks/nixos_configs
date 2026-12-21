{
  config,
  lib,
  pkgs,
  secrets,
  stablePkgs,
  ...
}:

{
  imports = [
    ../common.nix
    ./hardware-configuration.nix
  ];

  networking.hostName = "bead";

  # The LAN is IPv6-only: DHCPv6 for the ::bead lease and no DHCPv4 client
  # (see cafe), plus SLAAC with the same ::bead suffix as the lease, for the
  # same redundancy.
  networking.useDHCP = false;
  systemd.network.networks."40-end0" = {
    matchConfig.Name = "end0";
    networkConfig = {
      DHCP = "ipv6";
      IPv6AcceptRA = true;
    };
    ipv6AcceptRAConfig.Token = "::bead";
  };

  # Mainline instead of the Raspberry Pi kernel (linux_rpi4), which isn't in the
  # binary cache. Its ~62 MiB Image needs u-boot >= 2025.07 in /boot/efi (older ones
  # fit only ~36 MiB).
  boot.kernelPackages = pkgs.linuxPackages;
  # The SSD's ASMedia bridge (174c:55aa) passes SCSI UNMAP through as TRIM but
  # doesn't advertise it, so the kernel leaves discard off and fstrim.timer
  # silently does nothing. Untrimmed for six years, this DRAM-less SSD stalled
  # for up to two minutes under sustained writes. The cap keeps each trim under
  # the bridge's ~2 GiB UNMAP limit; the kernel would otherwise send up to 4 GiB.
  # The 120 s command timeout (default 30) waits out any stall that remains
  # instead of aborting and resetting the device.
  services.udev.extraRules =
    let
      ssdSetup = pkgs.writeShellScript "ssd-setup" ''
        for f in /sys"$1"/device/scsi_disk/*/provisioning_mode; do echo unmap > "$f"; done
        echo 1073741824 > /sys"$1"/queue/discard_max_bytes
        echo 120 > /sys"$1"/device/timeout
      '';
    in
    ''
      ACTION=="add", SUBSYSTEM=="block", KERNEL=="sd*[!0-9]", \
        ATTRS{idVendor}=="174c", ATTRS{idProduct}=="55aa", RUN+="${ssdSetup} %p"
    '';

  # The Pi-specific bits that used to come from nixos-hardware's raspberry-pi-4
  # module. u-boot (in /boot/efi) reads /boot/extlinux/extlinux.conf.
  boot.loader = {
    grub.enable = false;
    generic-extlinux-compatible.enable = true;
  };
  # The SSD hangs off the VL805 USB controller, which sits on PCIe and needs
  # its firmware loaded via the VideoCore before the root disk appears. Its
  # bridge is uas-capable, and usb-storage refuses such a device, so without
  # uas here the boot hangs after "Starting kernel".
  boot.initrd.availableKernelModules = [
    "pcie_brcmstb"
    "reset-raspberrypi"
    "usb_storage"
    "uas"
  ];
  # Warm reboots occasionally fail to re-enable the SSD's USB link ("Cannot
  # enable. Maybe the USB cable is bad?"), hanging in the initrd's emergency
  # mode with no way to recover short of a power cycle. 30 s (default: much
  # longer) is enough once the link is actually up; a boot that doesn't make
  # it reboots itself instead of waiting for a human.
  boot.initrd.systemd.settings.Manager.DefaultDeviceTimeoutSec = "30s";
  boot.initrd.systemd.services.emergency.serviceConfig.ExecStart = [
    ""
    "/bin/systemctl reboot --force"
  ];
  hardware.deviceTree.filter = "bcm2711-rpi-*.dtb";
  # 835 MB of linux-firmware, needed here only for the unused wifi and
  # Bluetooth. hardware-configuration.nix's not-detected.nix defaults it on.
  hardware.enableRedistributableFirmware = false;
  # ...so the wifi and Bluetooth drivers only fail and log about it, and wlan0
  # sits "configuring" in networkd forever. bead is wired-only.
  boot.blacklistedKernelModules = [
    "brcmfmac" # wifi; it's also what pulls in cfg80211 and its regulatory.db
    "hci_uart" # Bluetooth (the Pi's BT chip hangs off a UART)
  ];

  # The model and a nix evaluation (autoUpgrade) compete for little RAM.
  zramSwap.enable = true;

  # Define a user account. Don't forget to set a password with ‘passwd’.

  # AVAHI: Publish this server and its address on the network (bead.local)
  services.avahi = {
    enable = true;
    settings.publish = {
      disable-publishing = false;
      publish-addresses = true;
      publish-workstation = true;
    };
    extraServiceFiles = {
      ssh = "${pkgs.avahi}/etc/avahi/services/ssh.service";
      sftp = "${pkgs.avahi}/etc/avahi/services/sftp-ssh.service";
    };
  };

  # The API key gating llm.drasa.eu (services.nginx below), encrypted in the
  # repo (../secrets/bead.json) and decrypted at activation using bead's own
  # age key (see common.nix). Edit with: sops edit secrets/bead.json
  sops.defaultSopsFile = ../secrets/bead.json;
  # DynamicUser has no stable uid/gid to own the secret, so it's granted
  # access via a real, static group instead (see SupplementaryGroups below).
  sops.secrets.llama_cpp_api_key = {
    group = "llama-cpp-secrets";
    mode = "0440";
    # llama-server reads the key only at startup.
    restartUnits = [ "llama-cpp.service" ];
  };
  users.groups.llama-cpp-secrets = { };

  # llama.cpp: the model server, on loopback only. nginx terminates TLS and is
  # the only way in - https://llm.drasa.eu/ - so the port is never opened on any
  # LAN-facing address.
  services.llama-cpp = {
    enable = true;
    # From nixos-26.11 proper, not -small: the regular channel is fully built
    # and cached before it advances, so llama-cpp and its nodejs build tool are
    # fetched rather than compiled on the Pi.
    package = stablePkgs.llama-cpp;
    settings = {
      host = "::1";
      # Quality over speed. Measured on this Pi 4: this 4B Q4_K_M (2.7 GB) does
      # 1.6 tok/s on a short prompt and 2.5 tok/s of prompt processing; the 2B
      # Q4_K_S (1.2 GB) did 4.0 and 7.2. Generation is memory-bandwidth-bound,
      # so the weights are what matter.
      model = pkgs.fetchurl {
        url = "https://huggingface.co/unsloth/Qwen3.5-4B-GGUF/resolve/e87f176479d0855a907a41277aca2f8ee7a09523/Qwen3.5-4B-Q4_K_M.gguf";
        hash = "sha256-AP55hv9fa0Y+YkVYIRRgSdtvkxNgOTinCADR+2nvEaQ=";
      };
      # The defaults are sized for big GPU boxes. These put llama-server at
      # ~3.2 GiB, which leaves the ~300 MiB the rest of bead needs - only
      # because it is stopped while nixos-upgrade evaluates (see below).
      alias = "qwen3.5-4b";
      ctx-size = 8192; # 32 KiB of KV per token for this model
      ubatch-size = 256; # smaller compute buffer; default: 512
      parallel = 1; # default: 4 slots
      ctx-checkpoints = 2; # default: 32 per slot, ~50 MiB each for this model
      cache-ram = 0; # no cross-conversation prompt cache; default: 8 GiB
      reasoning = "off"; # it thinks by default; that takes minutes here
      # Qwen's recommended non-thinking sampling; the GGUF doesn't carry it.
      temp = 0.7;
      top-p = 0.8;
      top-k = 20;
      min-p = 0;
      presence-penalty = 1.5;
      api-key-file = secrets.llama_cpp_api_key.path;
      # bead has one job, so the weights are pinned rather than left evictable:
      # the kernel was already reclaiming them (workingset_refault_file was 56k
      # against a 3.7 GiB box), and every refault is a read from the USB disk,
      # where a device reset stalls a forward pass for 30 seconds.
      load-mode = "mlock";
    };
  };

  systemd.services.llama-cpp.serviceConfig = {
    # `--mlock` is only as good as this rlimit, and systemd is the only thing that
    # can raise it: the service runs as a dynamic user with no CAP_IPC_LOCK.
    LimitMEMLOCK = "infinity";

    # Grants the dynamic user read access to the sops secret above via its
    # static group, since DynamicUser has no fixed uid/gid of its own to chown it to.
    SupplementaryGroups = [ "llama-cpp-secrets" ];
  };

  # Evaluating the system takes ~1 GB, which the pinned model leaves no room
  # for. postStop runs whether the upgrade succeeds or fails.
  systemd.services.nixos-upgrade = {
    preStart = "${pkgs.systemd}/bin/systemctl stop llama-cpp.service";
    postStop = "${pkgs.systemd}/bin/systemctl start llama-cpp.service";
  };

  # The nightly garbage collection reads the whole store through the same USB
  # link, with only ~500 MiB free while the model is pinned. Daily is deliberate
  # - a predictable rhythm beats one longer weekly outage - so the LLM is
  # stopped for a minute or two at each GC and upgrade rather than OOM-killed.
  systemd.services.nix-gc = {
    preStart = "${pkgs.systemd}/bin/systemctl stop llama-cpp.service";
    postStop = "${pkgs.systemd}/bin/systemctl start llama-cpp.service";
  };

  # ~70 MiB of Python. sshd's own PerSourcePenalties throttles brute force, and
  # login is key-only.
  services.fail2ban.enable = lib.mkForce false;

  # TLS front-ends. `bead.drasa.eu` is public; `llm.drasa.eu` is open to the
  # internet too - the API key is the access control, not source address.
  services.nginx = {
    enable = true;
    # TLS 1.2 is ECDHE-only, so it's the weak path under the 2026 guidance.
    # TLS 1.3 keeps ML-KEM first, but doesn't force it: the router's monitor
    # can't do hybrid key exchange and falls back to X25519.
    sslProtocols = "TLSv1.3";
    virtualHosts = {
      "bead.drasa.eu" = {
        enableACME = true;
        forceSSL = true;
        default = true;
        locations."/" = {
          root = pkgs.writeTextDir "index.html" "Welcome to bead.";
        };
      };
      "llm.drasa.eu" = {
        enableACME = true;
        forceSSL = true;
        locations."/" = {
          proxyPass = "http://[::1]:${toString config.services.llama-cpp.settings.port}";
          extraConfig = ''
            proxy_buffering off;
            proxy_read_timeout 3600;
          '';
        };
      };
    };
  };

  # 80 carries the ACME challenge and the redirect; 443 the vhost itself.
  networking.firewall.allowedTCPPorts = [
    80
    443
  ];

  # This value determines the NixOS release from which the default
  # settings for stateful data, like file locations and database versions
  # on your system were taken. It‘s perfectly fine and recommended to leave
  # this value at the release version of the first install of this system.
  # Before changing this value read the documentation for this option
  # (e.g. man configuration.nix or on https://nixos.org/nixos/options.html).
  system.stateVersion = "20.03"; # Did you read the comment?
}
