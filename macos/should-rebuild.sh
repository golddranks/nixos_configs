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

ran=$(jq -r .nixpkgsRevision /run/current-system/darwin-version.json)
fetch "https://api.github.com/repos/NixOS/nixpkgs/activity?ref=nixpkgs-$release-darwin&per_page=100" |
  jq -e --arg ran "$ran" '
    (now - 7 * 86400 | todate) as $cutoff
    | (map(select(.after == $ran))[0].timestamp // "") as $ran_at
    | any(.[]; .timestamp > $ran_at and .timestamp <= $cutoff)' >/dev/null &&
  /usr/bin/osascript -e 'display notification "Running nixpkgs predates a channel release over a week old" with title "Run upgrade.sh"'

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
  jq -r --arg ran "$release" --arg newest "$newest" \
    --argjson lead "$EOL_LEAD_DAYS" '
    (now | floor) as $now
    | (map(select(.cycle == $ran))[0].eol // "") as $eol
    | (if $eol == "" then null
       else ($eol + "T00:00:00Z" | fromdateiso8601) end) as $eol_s
    | (if $eol_s == null then null
       else (($eol_s - $now) / 86400 | floor) end) as $days
    | (if $days == null then null
       else (((($days + 3) / 7) | floor) | if . < 1 then 1 else . end)
       end) as $weeks
    | if $days != null and $days < 0 then
        "NixOS \($ran) is past its end of life"
      elif $days != null and $days <= $lead then
        "NixOS \($ran) has \($weeks) weeks to EOL"
        + (if $newest != "" and $newest > $ran
           then "; \($newest) is out" else "" end)
      elif $newest != "" and $newest > $ran then
        "NixOS \($newest) is out; macos still runs \($ran)"
      else empty end')
[ -n "$msg" ] && /usr/bin/osascript -e 'on run argv' \
  -e 'display notification (item 1 of argv) with title "Move macos/flake.nix to the next release"' \
  -e 'end run' "$msg"

ver=$(/nix/var/nix/profiles/default/bin/nix --version)
fetch 'https://api.github.com/repos/DeterminateSystems/nix-src/releases?per_page=100' |
  jq -e --arg ver "$ver" '
    ($ver | "v" + capture("Determinate Nix (?<v>[0-9.]+)").v) as $tag
    | (map(select(.tag_name == $tag))[0].published_at // "") as $ver_at
    | any(.[]; .prerelease == false and .published_at > $ver_at)' >/dev/null &&
  /usr/bin/osascript -e 'on run argv' \
    -e 'display notification "A newer Determinate Nix release is out" with title (item 1 of argv)' \
    -e 'end run' "Run \`sudo determinate-nixd upgrade\`"
