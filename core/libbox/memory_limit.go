package libbox

import "strings"

const (
	// Budget part of the nominal 50 MiB extension allowance for Go allocations.
	appleNEMemoryLimitBytes     int64 = 50 * 1024 * 1024
	appleNESoftMemoryLimitBytes int64 = appleNEMemoryLimitBytes * 3 / 4
)

func applyAppleNEMemoryLimit(envValue string, setLimit func(int64) int64) bool {
	if strings.TrimSpace(envValue) != "" || setLimit == nil {
		return false
	}
	setLimit(appleNESoftMemoryLimitBytes)
	return true
}
