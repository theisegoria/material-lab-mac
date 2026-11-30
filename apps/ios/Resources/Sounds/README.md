UI sound cues for Material Capture, played by `AppSounds` (MaterialLabKit/Sources/MaterialLabSounds). Add one file per
cue, `<cue>.caf` (or `.wav`), 48 kHz: `shutter`, `captureSaved`, `deriveComplete`, `exportComplete`, `error`. The
`shutter` cue never plays while the camera makes the system shutter sound (always, with AVCapturePhotoOutput). A missing
file plays nothing.
