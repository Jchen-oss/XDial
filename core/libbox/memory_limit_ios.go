//go:build ios

package libbox

import (
	"os"
	"runtime/debug"
)

func init() {
	applyAppleNEMemoryLimit(os.Getenv("GOMEMLIMIT"), debug.SetMemoryLimit)
}
