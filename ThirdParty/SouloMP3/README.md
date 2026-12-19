# SouloMP3

Soulo links this dynamic framework for offline MP3 extraction. It uses the
portable encoder from LAME 3.100 under the LGPL. See LICENSE and COPYING.

The upstream files in Source are unchanged copies of libmp3lame/*.c,
libmp3lame/*.h, libmp3lame/vector/lame_intrin.h and include/lame.h.

- [Upstream](https://lame.sourceforge.io/)
- [Source archive](https://deb.debian.org/debian/pool/main/l/lame/lame_3.100.orig.tar.gz)
- SHA-256 `ddfe36cab873794038ae2c1210557ad34857a4b6bdc515785d1da9e175b1da1e`

Source/config.h configures the portable encoder for Apple targets. The
SouloMP3.c wrapper and public header accept 44.1 kHz stereo PCM in chunks
of up to 8192 frames. The SouloMP3 target in project.yml defines the build
settings. No command-line frontend, assembly or MP3 decoder is included.
