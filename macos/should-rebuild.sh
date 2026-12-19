#!/bin/sh
# Run daily by the should_rebuild agent (configuration.nix), with jq on PATH.
# Usage: should-rebuild.sh <running NixOS release, e.g. 26.05>
release=$1

# A run right after wake often starts before DNS and the route are up; plain
# curl -sf would then silently return nothing. Retry those and transient
# failures, as the checks assume the network a terminal session would have.
fetch() {
  /usr/bin/curl -sf --retry 5 --retry-delay 5 --retry-all-errors \
    --max-time 20 "$@"
}

# Notification text goes through argv so AppleScript needs no quoting.
notify() {
  /usr/bin/osascript -e 'on run argv' \
    -e 'display notification (item 2 of argv) with title (item 1 of argv)' \
    -e 'end run' "$1" "$2"
}

ran=$(jq -r .nixpkgsRevision /run/current-system/darwin-version.json)
fetch "https://api.github.com/repos/NixOS/nixpkgs/activity?ref=nixpkgs-$release-darwin&per_page=100" |
  jq -e --arg ran "$ran" '
    (now - 7 * 86400 | todate) as $cutoff
    | (map(select(.after == $ran))[0].timestamp // "") as $ran_at
    | any(.[]; .timestamp > $ran_at and .timestamp <= $cutoff)' >/dev/null &&
  notify "Run upgrade.sh" \
    "Running nixpkgs predates a channel release over a week old"

# Same lead as mon.lan's checkup: a release ending inside this window is stale,
# and the point is to move before support ends, not after.
EOL_LEAD_DAYS=28

# endoflife.date lags behind a new release (it has no 26.11 yet), so the newest
# cycle comes from nixpkgs, which cuts nixos-YY.MM at release time.
newest=$(fetch \
  'https://api.github.com/repos/NixOS/nixpkgs/git/matching-refs/heads/nixos-' |
  jq -r '[.[].ref | capture("^refs/heads/nixos-(?<c>[0-9]+[.][0-9]+)$").c]
    | max_by(split(".") | map(tonumber)) // empty')

msg=$(fetch https://endoflife.date/api/nixos.json |
  jq -r --arg running_release "$release" --arg newest_release "$newest" \
    --argjson lead "$EOL_LEAD_DAYS" '
    def release_tuple: split(".") | map(tonumber);
    (now | floor) as $now_unix
    | (map(select(.cycle == $running_release))[0].eol // null) as $eol
    | (if $eol == null then null
       else ($eol + "T00:00:00Z" | fromdateiso8601) end) as $eol_unix
    | (if $eol_unix == null then null
       else (($eol_unix - $now_unix) / 86400 | floor) end) as $days_to_eol
    | (if $newest_release == "" then false
       else ($newest_release | release_tuple) >
            ($running_release | release_tuple)
       end) as $has_newer_release
    | if $days_to_eol == null then empty
      elif $days_to_eol < 0 then
        "NixOS \($running_release) is past its end of life"
      elif $days_to_eol <= $lead then
        "NixOS \($running_release) has \($days_to_eol) days to EOL"
        + (if $has_newer_release then "; \($newest_release) is out"
           else "" end)
      elif $has_newer_release then
        "NixOS \($newest_release) is out; macos still runs \($running_release)"
      else empty end')
[ -n "$msg" ] && notify "Move macos/flake.nix to the next release" "$msg"

ver=$(/nix/var/nix/profiles/default/bin/nix --version)
fetch 'https://api.github.com/repos/DeterminateSystems/nix-src/releases?per_page=100' |
  jq -e --arg ver "$ver" '
    ($ver | "v" + capture("Determinate Nix (?<v>[0-9.]+)").v) as $tag
    | (map(select(.tag_name == $tag))[0].published_at // "") as $ver_at
    | any(.[]; .prerelease == false and .published_at > $ver_at)' >/dev/null &&
  notify "Run \`sudo determinate-nixd upgrade\`" \
    "A newer Determinate Nix release is out"
