set -gx PYENV_ROOT "$HOME/.pyenv"

set -gx EDITOR nvim
set -gx READER sioyek
set -gx TERMINAL kitty
set -gx BROWSER zen-twilight
set -gx VIDEO mpv
set -gx IMAGE imv
set -gx COLORTERM truecolor
set -gx OPENER xdg-open
set -gx PAGER bat

# The NectarLink CLI otherwise uses its own client identity (Nectarlink/cli),
# which has no pairings. Point it at the desktop app's data dir.
set -gx NECTARLINK_DATA_DIR "$HOME/.local/share/Nectarlink"

set -gx LF_BOOKMARK_PATH "$HOME/.config/lf/bookmark"
