//go:build dot && iris

package buttons

import "time"

const longHoldAfter = 5 * time.Second

// codes are the Iris's evdev key codes. The four physical buttons are polled via GPIO
// (iris.go boardPoll) and do not need entries here, but Has() reads from this map to
// report which buttons exist — the codes are those adc_keypad would generate.
var codes = map[uint16]Name{
	114: VolumeDown,
	115: VolumeUp,
	116: Mute,
}

var notButtons = map[string]bool{
	"input_btrcu":  true,
	"aml_vkeypad":  true,
	"mc3416_input": true,
	"adc_keypad":   true,
}
