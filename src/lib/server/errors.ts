// Shared RPC error-code → HTTP status map. The RPCs stay the authority on
// what failed; route shells only translate the error string to a status.

/** Map an RPC error code to an HTTP status (RPCs stay the authority). */
export function rpcErrorStatus(error: string | undefined): number {
	switch (error) {
		case 'cell_occupied':
		case 'not_your_pixel':
		case 'pixel_not_found':
			return 409;
		case 'permission_denied':
		case 'forbidden':
			return 403;
		case 'invalid_params':
		case 'invalid_window':
		case 'missing_announcement':
		case 'no_targets':
			return 422;
		case 'unknown_district':
			return 404;
		default:
			return 400;
	}
}