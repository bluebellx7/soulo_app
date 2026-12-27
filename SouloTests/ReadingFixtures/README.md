# Decoder regression samples (test target only)

RAR files: https://github.com/mtgto/Unrar.swift at `7216007a38ac122dbdeae26cfdaf7f10775c868f`, `Tests/UnrarTests/fixture`. Encrypted samples use `password`. Include RAR4/RAR5, Unicode names, encrypted data/header, corrupt CRC and unsupported multi-volume input.

MOBI files: https://github.com/bfabiszewski/libmobi, `tests/samples`: `sample-obfuscated-fonts` is KF8 (MOBI version 8); `sample-unicode-huffdic` exercises HuffDic; `sample-textread` is PalmDOC. Source license copied alongside. These are never included in the application target.

Other test content (TXT, EPUB, WAV, PDF, MOBI, Print Replica AZW4) is authored/generated inside `ReadingToolsTests.swift`; the EPUB contains a deliberately blocked script.

`playback-h264-aac.mp4` is an 8-second generated test pattern with silent AAC audio, created using FFmpeg `testsrc2` and `anullsrc`. It verifies local H.264/AAC playback, seek and resume, without third-party media.

`playback-vp9-opus.webm` is a five-second FFmpeg test pattern with a sine-wave Opus track for extended-decoder playback and seeking over HTTP Range.

`torrent-stream-h264-aac.mkv` contains the same encoded samples as the MP4 torrent fixture, copied into Matroska without re-encoding.

`HLSEncryptedFragments/speech-zh.frag` pairs the existing H.264 test pattern with the first six seconds of `DeviceAcceptance/speech-zh.wav`. This single HLS segment exercises AVPlayer's audio sample output before and after seeking. It is bundled only with the tests. Reproduce from this directory with FFmpeg and the local fixture key.

```sh
tmp=$(mktemp -d)
printf '%s\n' enc.key HLSEncryptedFragments/key.bin > "$tmp/test-key.info"
ffmpeg -i playback-h264-aac.mp4 -i DeviceAcceptance/speech-zh.wav \
  -map 0:v:0 -map 1:a:0 -c:v copy -c:a aac -ar 16000 -b:a 32k -t 6 \
  -f hls -hls_playlist_type vod -hls_time 10 -hls_key_info_file "$tmp/test-key.info" \
  -hls_segment_filename "$tmp/voice%d.ts" "$tmp/voice.m3u8"
cp "$tmp/voice0.ts" HLSEncryptedFragments/speech-zh.frag
```
