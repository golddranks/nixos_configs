# Package lists for every host, the Mac included;
# each host's config decides where they're installed.
pkgs: {
  # System-wide on the servers, where root needs them too.
  base = with pkgs; [
    git
    vim
    wget
    rsync
    socat
  ];
  # kon's own command-line tools, in kon's profile.
  personal = with pkgs; [
    ripgrep
    fd
    tree
    pstree
    jq
    sd
    zstd
    jujutsu
    dutree
    wireguard-tools
  ];
}
