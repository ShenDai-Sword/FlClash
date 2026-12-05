//go:build ios

package core

import "runtime/debug"

// Keep the Go heap comfortably under iOS NEPacketTunnelProvider's ~50MB Jetsam limit.
func init() {
	debug.SetGCPercent(20)
	debug.SetMemoryLimit(35 << 20) // 35 MiB soft limit
}
