# Learnings

## macOS input sources

- A keyboard layout bundle can set a custom input source ID
  (a `TISInputSourceID` key in the `KLInfo_…` dict of its `Info.plist`).
  macOS reports that ID only while the layout is enabled;
  while disabled, it reports `<CFBundleIdentifier>.keylayout.<layout name without spaces>`.
  Without the key, the derived ID is used in both states, so lookups by ID always work.
- 英数 goes to the last-selected keyboard layout in script group 0 (Roman).
  A layout in group 126 (Unicode, the default in layout editors)
  loses to any enabled Apple layout, even when it was selected more recently.
  The group is the `group` attribute of `<keyboard>` in the `.keylayout`.
- A newly installed layout bundle can't be enabled until the next login;
  `TISEnableInputSource` returns success but changes nothing.
- The Japanese IME's settings only offer Apple's layouts for romaji typing.
  A custom one can still be set with the
  `com.apple.inputmethod.Kotoeri` `JIMPrefRomajiKeyboardLayoutKey` default.

## Post-quantum TLS (checked 2026-12-01)

- nginx with OpenSSL 3.5+ negotiates X25519MLKEM768 by default;
  cafe's and bead's vhosts do, with no TLS settings.
- vaultwarden can't, on its own connections (SMTP, push):
  1.37.5 uses rustls with the ring backend, which has no ML-KEM
  (the OpenSSL it links isn't used for TLS).
- Mailgun's EU SMTP does X25519MLKEM768 on 587 (STARTTLS),
  but only TLS 1.2 with classic X25519 on 465.
  With vaultwarden's TLS, neither port helps,
  so the SMTP password is rotated periodically instead.
- Checking a server: `openssl s_client -connect <host>:<port> -groups X25519MLKEM768 -brief`
  (OpenSSL 3.5+, e.g. from `nix-shell -p openssl`; add `-starttls smtp` for 587)
  prints `Negotiated TLS1.3 group: X25519MLKEM768`, or fails the handshake.
- Checking a Rust binary's TLS stack: grep it for crate paths,
  e.g. `grep -aoE '/(rustls|ring|aws-lc-rs|native-tls)-[0-9.]+/' <binary> | sort -u`.

## sops with post-quantum age keys

- Get a key's recipient with `age-keygen -y <key file>`, never by reading the file:
  the private key is on the line right after the `# public key:` comment.
- A new host's key has to be made by hand with `age-keygen -pq`, before deploying:
  sops-nix's `generateKey` makes a classic key,
  and a missing `sops.age.keyFile` fails all of the host's secrets.
- `sops updatekeys` keeps the data key, so a removed recipient can still decrypt new versions
  by unwrapping the key from old ones in git; follow it with `sops rotate -i`.
- `vaultwarden.env` is a systemd `EnvironmentFile`, which mangles a value with a backslash or newline,
  a leading quote, or spaces at either end; check new secrets for those.

## SSH agent on the hosts

- **gpg-agent acting as the SSH agent keeps the keys itself.** `SSH_AUTH_SOCK`
  pointed at `.../gnupg/S.gpg-agent.ssh`; keys added with `ssh-add` live in
  `~/.gnupg/private-keys-v1.d/<keygrip>.key` and are enabled by a keygrip line
  in `~/.gnupg/sshcontrol`. `ssh-add -d` and `-D` print success and leave the
  identity listed, because gpg-agent ignores them: delete the `sshcontrol`
  line and the `.key`, then `gpg-connect-agent reloadagent /bye`. Removing
  `~/.ssh/id_*` alone revokes nothing.

## SSH keys on the Mac

- **Bitwarden's SSH-key item type takes RSA and Ed25519 only.** A P-384
  private key is refused with "non-supported key type", so the host key can't
  live in the vault and stays a passphrase-protected file with the Keychain.
  A passphrase-protected RSA key does import, and the desktop agent then
  serves it: `IdentityAgent` points at
  `~/Library/Containers/com.bitwarden.desktop/Data/.bitwarden-ssh-agent.sock`.
