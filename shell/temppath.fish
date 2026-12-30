# temppath integration helper for fish.
# Add this single line to ~/.config/fish/config.fish:
#   source "/path/to/temppath/shell/temppath.fish"

set -l _temppath_root "$TEMPPATH_DIR"
if test -z "$_temppath_root"
    set _temppath_root /tmp/path
end
switch $_temppath_root
    case '/*'
    case '*'
        set _temppath_root "$PWD/$_temppath_root"
end
set -l _temppath_integration "$_temppath_root/.temppath/integration.fish"
if test -f "$_temppath_integration"
    source "$_temppath_integration"
end
