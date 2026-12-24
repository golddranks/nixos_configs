{
  pkgs,
  ...
}:
let
  # The ciphertext lives in the store, so the daemon does not depend on where
  # a checkout of this repository is kept. The age key is the plaintext secret
  # and stays on this Mac, outside the store.
  kageJson = builtins.path { path = ../secrets/kage.json; };
  sharedJson = builtins.path { path = ../secrets/shared.json; };
  ageKeyFile = "/Users/kon/Library/Application Support/sops/age/keys.txt";

  # The loop body; runtimeInputs is what puts wg-quick, wg and sops on its
  # PATH, since launchd starts it with almost nothing.
  skeletorlan = pkgs.writeShellApplication {
    name = "skeletorlan";
    runtimeInputs = with pkgs; [
      sops
      wireguard-go
      wireguard-tools
    ];
    text =
      builtins.replaceStrings
        [ "@KAGE_JSON@" "@SHARED_JSON@" "@AGE_KEY_FILE@" ]
        [ "${kageJson}" "${sharedJson}" ageKeyFile ]
        (builtins.readFile ./skeletorlan.sh);
  };
in
{
  # A root job rather than the WireGuard GUI app's Network Extension: another
  # VPN app can disable an extension, but not a utun the kernel and wireguard-go
  # own. The profile carries no default route, so there is no route conflict
  # with a VPN that does; only its kill switch could get in the way.
  launchd.daemons.skeletorlan = {
    serviceConfig = {
      Label = "eu.drasa.skeletorlan";
      ProgramArguments = [ "${skeletorlan}/bin/skeletorlan" ];
      RunAtLoad = true;
      # A converge-once job, so launchd is the scheduler: the same timer-plus-oneshot
      # shape as hato's wireguard-dynamic-refresh, with no long-running process to
      # supervise and no keepalive bookkeeping.
      StartInterval = 60;
      # wg-quick backgrounds wireguard-go; without this, launchd would kill it as
      # soon as the run exits, taking the interface with it.
      AbandonProcessGroup = true;
      StandardOutPath = "/var/log/skeletorlan.log";
      StandardErrorPath = "/var/log/skeletorlan.log";
    };
  };

  # .lan goes to mon over the tunnel and everything else keeps the resolvers it
  # had. `DNS =` in the profile would instead re-point the primary network
  # service, which a Wi-Fi -> tether switch strands.
  #
  # Written rather than linked into the store: the same reason as the keyboard
  # layout above, whether mDNSResponder follows a store symlink is untested.
  system.activationScripts.postActivation.text = ''
    resolver=/etc/resolver/lan
    if ! grep -qxF 'nameserver fd42:6d6f:6e00::1' "$resolver" 2>/dev/null; then
      install -d -m 0755 /etc/resolver
      printf '%s\n' 'nameserver fd42:6d6f:6e00::1' > "$resolver"
      /usr/bin/killall -HUP mDNSResponder 2>/dev/null || true
    fi
  '';
}
