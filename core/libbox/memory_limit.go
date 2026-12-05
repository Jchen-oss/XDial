package libbox

import "strings"

const (
	// Apple iOS / tvOS Network Extension processes have a hard 50 MiB Jetsam limit.
	// Keeping Go's soft memory limit at 3/4 of that budget matches sing-box's
	// official libbox NE default so GC paces smoothly under bursty live/CDN traffic.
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
