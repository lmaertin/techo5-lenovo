//go:build iris

package clockdisplay

import (
	"strings"
	"time"

	"github.com/HuskerMinion/techo5/echod/internal/config"
	"github.com/HuskerMinion/techo5/echod/internal/feature/home"
	"github.com/HuskerMinion/techo5/echod/internal/hardware/ambient"
	"github.com/HuskerMinion/techo5/echod/internal/hardware/segclock"
)

// irisLux reads the STK3311 through hardware/ambient: the kernel's own reading of it is always 0.
func irisLux() func() (float64, bool) {
	return func() (float64, bool) {
		lux, _, ok := ambient.Get().Current()
		return lux, ok
	}
}

// irisWeather fills the Iris-only Face fields from the current weather and time.
func irisWeather(f *segclock.Face, now time.Time, clock24 bool) {
	f.WeatherIcon = -1
	f.WeatherIcon2 = -1
	f.Weekday = int(now.Weekday())

	if !clock24 {
		if now.Hour() >= 12 {
			f.PM = 1
		} else {
			f.PM = 0
		}
	}

	w := home.Get().Weather()
	if w.Temp == "" && w.Condition == "" {
		return
	}
	if t := w.Temp; t != "" {
		t = strings.TrimSuffix(t, "°")
		if dot := strings.Index(t, "."); dot >= 0 {
			t = t[:dot]
		}
		t = strings.TrimLeft(t, "-")
		if len(t) > 2 {
			t = t[len(t)-2:]
		}
		f.Temperature = t
		f.Celsius = !config.Get().Home.Fahrenheit()
	}

	if h := w.Humidity; h != "" {
		h = strings.TrimSuffix(h, "%")
		if len(h) > 2 {
			h = h[len(h)-2:]
		}
		f.Humidity = h
	}

	f.WeatherIcon, f.WeatherIcon2 = segclock.WeatherIconsFor(w.Condition)
	f.Thunder = segclock.IsThunder(w.Condition)
	f.Rain = segclock.IsRain(w.Condition)
}
