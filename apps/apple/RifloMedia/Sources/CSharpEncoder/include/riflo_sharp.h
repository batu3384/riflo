#pragma once
#include <stdint.h>

typedef struct RifloSharpEncoder RifloSharpEncoder;

RifloSharpEncoder *riflo_sharp_open(int width, int height, int fps, int bitrate);
int riflo_sharp_encode_i444(RifloSharpEncoder *encoder,
                            const uint8_t *y, int y_stride,
                            const uint8_t *u, int u_stride,
                            const uint8_t *v, int v_stride,
                            int force_key,
                            const uint8_t **bytes, int *size, int *keyframe);
void riflo_sharp_close(RifloSharpEncoder *encoder);
