//go:build ios

package libbox

import (
	"os"
	"runtime/debug"
)

// ApplyTunnelMemoryLimit sets the Go memory budget for the calling PacketTunnel
// extension process. Call it before preparing the tunnel configuration.
func ApplyTunnelMemoryLimit() {
	applyAppleNEMemoryLimit(os.Getenv("GOMEMLIMIT"), debug.SetMemoryLimit)
}
