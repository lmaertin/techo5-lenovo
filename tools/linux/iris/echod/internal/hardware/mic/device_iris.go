//go:build dot && iris

package mic

import (
	"encoding/binary"
	"fmt"

	"github.com/HuskerMinion/techo5/echod/internal/lib/alsa"
)

// The Lenovo Smart Clock Essential with Alexa (CD-4N342Y, "Iris"): an Amlogic AXG (A113X) Buildroot
// device with PDM microphones on hw:0,1. The PDM codec accepts S16_LE, S24_LE or S32_LE, 1–16
// channels, 8–96 kHz. We open it at S32_LE, 4 channels, 16 kHz. Only ch0 and ch1 carry microphone
// audio; ch2 and ch3 are saturated (probably unconnected PDM lanes). No hardware loopback. The 32-bit
// samples carry 24 bits of data in the lower three bytes, repacked into S24_3LE so the rest of the
// pipeline sees the same format as an Echo Dot.
const (
	Channels      = 4
	CaptureDevice = 1 // hw:0,1 PDM capture

	Mics    = 2
	maxMics = 2

	// No hardware loopback in the PDM stream. ch2+ch3 are dead lanes, not references.
	RefFirst = 2
	Refs     = 0

	CenterMic   = 0
	CancelOnMix = false

	irisCaptureRate     = 16000
	irisCaptureChannels = 4
	irisCaptureBits     = 32
)

func boardReferenceFollows() bool { return false }

// No ADC routing controls on the AXG PDM — the PDM codec has no TLV320-style mixer.
var adcs []string

// MediaService is the init service that holds the capture device on a fresh boot.
const MediaService = "S48avs"

const VendorBeamformer = false
const vendorBeamformerSkipped = false

func resetsOnMute() bool { return false }

func setBoardGain(*alsa.Mixer, int) bool { return false }

// openDevice opens the PDM capture at S32_LE and wraps it to deliver S24_3LE frames.
func openDevice() (capture, error) {
	cfg := alsa.Config{
		Channels:   irisCaptureChannels,
		Rate:       irisCaptureRate,
		Format:     alsa.FormatS32_LE,
		Bits:       irisCaptureBits,
		PeriodSize: FrameSamples,
		Periods:    32,
	}
	pcm, err := alsa.Open(Card, CaptureDevice, cfg)
	if err != nil {
		return nil, fmt.Errorf("iris: opening PDM capture: %w", err)
	}
	return &irisCapture{pcm: pcm}, nil
}

// irisCapture wraps an S32_LE ALSA stream and repacks each read into S24_3LE: for every 4-byte
// sample, the lower 3 bytes (little-endian: bytes 0, 1, 2) are kept and byte 3 (the sign extension)
// is dropped. The caller's buffer is sized for S24_3LE (Channels * 3 bytes per frame).
type irisCapture struct {
	pcm *alsa.Capture
	buf []byte // scratch for the wider S32_LE read
}

func (c *irisCapture) Read(out []byte) (int, error) {
	// out is sized for S24_3LE: Channels * 3 bytes per frame.
	// We need Channels * 4 bytes per frame for S32_LE.
	s24FrameBytes := Channels * 3
	s32FrameBytes := Channels * 4
	frames := len(out) / s24FrameBytes

	need := frames * s32FrameBytes
	if len(c.buf) < need {
		c.buf = make([]byte, need)
	}

	n, err := c.pcm.Read(c.buf[:need])
	if err != nil {
		return 0, err
	}

	// Repack S32_LE → S24_3LE: take bytes 0,1,2 of each 4-byte sample.
	gotFrames := n / s32FrameBytes
	dst := 0
	for f := range gotFrames {
		for ch := range Channels {
			src := f*s32FrameBytes + ch*4
			// AXG PDM: 24-bit data in the lower 3 bytes of a 32-bit LE word,
			// same layout as athena's TLV320ADC5140.
			v := int32(binary.LittleEndian.Uint32(c.buf[src:]))
			// Clamp to 24-bit range and pack as S24_3LE.
			if v > 1<<23-1 {
				v = 1<<23 - 1
			} else if v < -1<<23 {
				v = -1 << 23
			}
			out[dst] = byte(v)
			out[dst+1] = byte(v >> 8)
			out[dst+2] = byte(v >> 16)
			dst += 3
		}
	}
	return dst, nil
}

func (c *irisCapture) Close() error {
	return c.pcm.Close()
}

func (c *irisCapture) Config() alsa.Config {
	return alsa.Config{
		Channels: Channels,
		Rate:     Rate,
		Format:   alsa.FormatS24_3LE,
		Bits:     Bits,
	}
}
