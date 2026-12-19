#include "../include/SouloMP3.h"
#include "lame.h"
#include <stdlib.h>

enum { maxFrames = 8192 };
struct SouloMP3Writer {
    lame_t encoder;
    FILE *file;
    unsigned char buffer[maxFrames * 5 / 4 + 7200];
};

void SouloMP3Close(SouloMP3Writer *writer) {
    if (writer->file) fclose(writer->file);
    if (writer->encoder) lame_close(writer->encoder);
    free(writer);
}

SouloMP3Writer *SouloMP3Open(const char *path) {
    SouloMP3Writer *writer = calloc(1, sizeof(*writer));
    if (!writer) return NULL;
    lame_t lame = writer->encoder = lame_init();
    if (!lame || lame_set_num_channels(lame, 2) < 0 ||
        lame_set_in_samplerate(lame, 44100) < 0 ||
        lame_set_out_samplerate(lame, 44100) < 0 ||
        lame_set_brate(lame, 192) < 0 || lame_set_quality(lame, 2) < 0 ||
        lame_set_bWriteVbrTag(lame, 1) < 0 || lame_init_params(lame) < 0 ||
        !(writer->file = fopen(path, "w+b"))) {
        SouloMP3Close(writer);
        return NULL;
    }
    return writer;
}

static bool writeBytes(SouloMP3Writer *writer, int count) {
    return count >= 0 && fwrite(writer->buffer, 1, (size_t)count, writer->file) == (size_t)count;
}

bool SouloMP3Append(SouloMP3Writer *writer, int16_t *pcm, int32_t frames) {
    if (!writer->file || frames <= 0 || frames > maxFrames) return false;
    return writeBytes(writer, lame_encode_buffer_interleaved(writer->encoder, pcm, frames,
                                                             writer->buffer, sizeof(writer->buffer)));
}

bool SouloMP3Finish(SouloMP3Writer *writer) {
    if (!writer->file || !writeBytes(writer, lame_encode_flush(writer->encoder, writer->buffer,
                                                              sizeof(writer->buffer)))) return false;
    // Rewrite the first frame with duration, delay, padding and seek metadata.
    lame_mp3_tags_fid(writer->encoder, writer->file);
    bool valid = ferror(writer->file) == 0;
    int result = fclose(writer->file);
    writer->file = NULL;
    return valid && result == 0;
}
