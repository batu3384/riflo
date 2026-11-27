#include "riflo_sharp.h"
#include <TargetConditionals.h>
#include <stdlib.h>
#include <string.h>

#if TARGET_OS_OSX
#include <x264.h>

struct RifloSharpEncoder {
    x264_t *encoder;
    x264_picture_t picture;
    uint8_t *bitstream;
    int bitstream_size;
    int width;
    int height;
};

RifloSharpEncoder *riflo_sharp_open(int width, int height, int fps, int bitrate) {
    if (width < 2 || height < 2 || fps < 1) {
        return NULL;
    }
    x264_param_t param;
    if (x264_param_default_preset(&param, "ultrafast", "zerolatency") < 0) {
        return NULL;
    }
    param.i_csp = X264_CSP_I444;
    param.i_width = width;
    param.i_height = height;
    param.i_fps_num = fps;
    param.i_fps_den = 1;
    param.i_keyint_max = fps;
    param.b_repeat_headers = 1;
    param.b_annexb = 0;
    param.b_vfr_input = 0;
    param.rc.i_rc_method = X264_RC_ABR;
    param.rc.i_bitrate = bitrate > 0 ? bitrate / 1000 : 8000;
    param.i_threads = 1;
    if (x264_param_apply_profile(&param, "high444") < 0) {
        return NULL;
    }
    x264_t *encoder = x264_encoder_open(&param);
    if (!encoder) {
        return NULL;
    }
    RifloSharpEncoder *box = calloc(1, sizeof(*box));
    if (!box) {
        x264_encoder_close(encoder);
        return NULL;
    }
    box->encoder = encoder;
    box->width = width;
    box->height = height;
    if (x264_picture_alloc(&box->picture, X264_CSP_I444, width, height) < 0) {
        x264_encoder_close(encoder);
        free(box);
        return NULL;
    }
    return box;
}

int riflo_sharp_encode_i444(RifloSharpEncoder *encoder,
                            const uint8_t *y, int y_stride,
                            const uint8_t *u, int u_stride,
                            const uint8_t *v, int v_stride,
                            int force_key,
                            const uint8_t **bytes, int *size, int *keyframe) {
    if (!encoder || !y || !u || !v || !bytes || !size) {
        return -1;
    }
    if (keyframe) {
        *keyframe = 0;
    }
    for (int row = 0; row < encoder->height; row++) {
        memcpy(encoder->picture.img.plane[0] + row * encoder->picture.img.i_stride[0], y + row * y_stride, encoder->width);
        memcpy(encoder->picture.img.plane[1] + row * encoder->picture.img.i_stride[1], u + row * u_stride, encoder->width);
        memcpy(encoder->picture.img.plane[2] + row * encoder->picture.img.i_stride[2], v + row * v_stride, encoder->width);
    }
    encoder->picture.i_type = force_key ? X264_TYPE_IDR : X264_TYPE_AUTO;
    encoder->picture.i_pts += 1;
    x264_nal_t *nals = NULL;
    int nal_count = 0;
    x264_picture_t output;
    int encoded = x264_encoder_encode(encoder->encoder, &nals, &nal_count, &encoder->picture, &output);
    if (encoded < 0) {
        return -1;
    }
    int total = 0;
    for (int i = 0; i < nal_count; i++) {
        total += nals[i].i_payload;
    }
    if (total <= 0) {
        return -1;
    }
    uint8_t *buffer = realloc(encoder->bitstream, (size_t)total);
    if (!buffer) {
        return -1;
    }
    encoder->bitstream = buffer;
    encoder->bitstream_size = total;
    int offset = 0;
    for (int i = 0; i < nal_count; i++) {
        memcpy(buffer + offset, nals[i].p_payload, (size_t)nals[i].i_payload);
        offset += nals[i].i_payload;
    }
    *bytes = buffer;
    *size = total;
    if (keyframe) {
        *keyframe = output.b_keyframe;
    }
    return 0;
}

void riflo_sharp_close(RifloSharpEncoder *encoder) {
    if (!encoder) {
        return;
    }
    x264_picture_clean(&encoder->picture);
    x264_encoder_close(encoder->encoder);
    free(encoder->bitstream);
    free(encoder);
}
#else
struct RifloSharpEncoder { int unused; };

RifloSharpEncoder *riflo_sharp_open(int width, int height, int fps, int bitrate) {
    (void)width; (void)height; (void)fps; (void)bitrate;
    return NULL;
}
int riflo_sharp_encode_i444(RifloSharpEncoder *encoder,
                            const uint8_t *y, int y_stride,
                            const uint8_t *u, int u_stride,
                            const uint8_t *v, int v_stride,
                            int force_key,
                            const uint8_t **bytes, int *size, int *keyframe) {
    (void)encoder; (void)y; (void)y_stride; (void)u; (void)u_stride; (void)v; (void)v_stride;
    (void)force_key; (void)bytes; (void)size; (void)keyframe;
    return -1;
}
void riflo_sharp_close(RifloSharpEncoder *encoder) { (void)encoder; }
#endif
