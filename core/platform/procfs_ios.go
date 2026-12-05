//go:build ios

package platform

import "net"

func QuerySocketUidFromProcFs(source, target net.Addr) int {
	return -1
}
