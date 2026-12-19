# Interactive Nushell config for kon, symlinked by nix-darwin.
$env.config.show_banner = false

# zsh's init execs nu when Ghostty starts it; keep nested zsh out of that.
$env.NU_STARTED = "1"

# Put ~/bin on PATH like zsh does; path add deduplicates it.
use std/util "path add"
path add "~/bin"

# Replace Nu's structured ls with eza for a grouped, colored listing.
alias ls = ^eza --group-directories-first --icons
