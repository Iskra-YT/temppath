// Shared fault values for all temppath modules.
module temppath::err;

excuse
{
	NOT_INITIALIZED,
	ALREADY_EXISTS,
	NOT_FOUND,
	INVALID_NAME,
	INVALID_CONFIG,
	NOT_A_SYMLINK,
	TARGET_MISMATCH,
	LOCK_FAILED,
	EXEC_NOT_FOUND,
	SYMLINK_PERMISSION,
	IO_ERROR,
	UNSUPPORTED,
}
