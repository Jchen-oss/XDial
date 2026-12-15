//go:build harmony && arm64

package main

import "C"

import "github.com/kafeifei/xdial/core/libbox"

//export XDialCheckCore
func XDialCheckCore() C.int {
	instance := libbox.New(nil)
	if instance.IsRunning() || instance.Stop() != nil || instance.IsRunning() {
		return 1
	}
	return 0
}

func main() {}
