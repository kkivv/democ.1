package auth

import (
	"context"
	"errors"
)

var (
	ErrAdditionalAuth  = errors.New("ADDITIONAL_AUTH_REQUIRED")
	ErrInvalidResponse = errors.New("INVALID_AUTH_RESPONSE")
	ErrRejected        = errors.New("AUTH_RESPONSE_REJECTED")
)

func sanitized(ctx context.Context, err error) error {
	if ctx != nil {
		if ctxErr := ctx.Err(); ctxErr != nil {
			return ctxErr
		}
	}
	if errors.Is(err, ErrAdditionalAuth) || errors.Is(err, context.Canceled) || errors.Is(err, context.DeadlineExceeded) {
		return err
	}
	return errors.New("AUTH_FAILED")
}
