# SmoothClip-MKV

An independent MKV-conversion development branch based on the original SmoothClip app. The original `itssmvr/SmoothClip` repository is kept separate and is not modified.

## App experience

The Home, Player and Settings tabs, visual layout, and original app icon are retained from SmoothClip. The Home conversion picker accepts MKV files.

## MKV to 60 fps conversion

- MKV video is prepared as a video-only MP4 for the existing AVFoundation / VideoToolbox frame-interpolation pipeline.
- The original MKV is retained as the audio source until the final export is complete.
- The existing conversion controls and interpolation pipeline are reused; this is frame conversion, not just a playback-rate change.
- The final result is an MP4 containing the interpolated video and every source audio track.

## Audio handling

Each audio stream is inspected separately:

| Source audio codec | Final MP4 handling |
| --- | --- |
| AAC | Stream copy |
| AC-3 | Stream copy |
| E-AC-3 | Stream copy |
| MP3 | Stream copy |
| ALAC | Stream copy |
| DTS / DTS-HD | Encode that track to AAC |
| TrueHD | Encode that track to AAC |
| Other audio codecs | Encode that track to AAC for compatibility |

The export is checked with FFprobe to confirm that the audio-track count and expected output codecs are present. This track-preservation policy applies to normal-speed smoothing; the app's existing 2x/4x slow-motion mode continues to omit audio rather than silently changing its playback speed.

## Build

Codemagic workflow: `codemagic.yaml`.

FFmpegKitNext v9.0.2 is source-only, so the build first creates the iOS XCFrameworks and local Swift package using the official Nix build script. The workflow prints the FFmpegKitNext `build.log` when that stage fails.

A successful source commit or static review does not mean the iOS app has already been built or tested on a device. Device playback and real-file conversion still need verification from a successful IPA.
