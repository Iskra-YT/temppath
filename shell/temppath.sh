# temppath integration helper for sh / bash / zsh / dash / ksh.
# Add this single line to your shell startup file:
#   . "/path/to/temppath/shell/temppath.sh"
# It only sources temppath's generated integration file when one exists,
# and never edits your shell startup file or permanent PATH settings.

_temppath_root=${TEMPPATH_DIR:-/tmp/path}
case $_temppath_root in
	/*) ;;
	*) _temppath_root="$PWD/$_temppath_root" ;;
esac
_temppath_integration="$_temppath_root/.temppath/integration.sh"
if [ -f "$_temppath_integration" ]; then
	. "$_temppath_integration"
fi
unset _temppath_root _temppath_integration
