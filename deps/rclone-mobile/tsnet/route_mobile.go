//go:build darwin || android

package tsnet

import "tailscale.com/net/netmon"

// SetDefaultRouteInterface forwards the OS's current default interface
// (from NWPathMonitor) to netmon; on Darwin netmon prefers it over the
// routing-table guess, so Wi-Fi <-> cellular switches are picked up at once.
func SetDefaultRouteInterface(ifName string) {
	netmon.UpdateLastKnownDefaultRouteInterface(ifName)
}
