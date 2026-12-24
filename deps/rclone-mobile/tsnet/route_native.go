//go:build !darwin && !android

package tsnet

// On these platforms netmon tracks the default route directly.
func SetDefaultRouteInterface(string) {}
