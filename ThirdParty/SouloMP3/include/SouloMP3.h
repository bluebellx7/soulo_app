#pragma once
#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct SouloMP3Writer SouloMP3Writer;
SouloMP3Writer * _Nullable SouloMP3Open(const char * _Nonnull path);
// Interleaved 44.1 kHz signed 16-bit stereo PCM. Count is per channel.
bool SouloMP3Append(SouloMP3Writer * _Nonnull writer, int16_t * _Nonnull pcm, int32_t frames);
bool SouloMP3Finish(SouloMP3Writer * _Nonnull writer);
void SouloMP3Close(SouloMP3Writer * _Nonnull writer);

#ifdef __cplusplus
}
#endif
