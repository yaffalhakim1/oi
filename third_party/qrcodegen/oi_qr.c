/*
 * QR Codes for `oi pair`, on Project Nayuki's encoder (MIT, see qrcodegen.c).
 *
 * The terminal renderer packs two module rows into one text row with half
 * blocks. Dark modules stay the terminal background and light modules draw the
 * blocks, which keeps the code readable on a dark terminal (the same choice
 * OpenCode makes in its `renderUnicodeCompact`).
 *
 * OI_QR_PGM=/path asks for a PGM copy of the same matrix. It exists so a test
 * can decode the result with a real QR reader; nothing in normal use sets it.
 */

#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "qrcodegen.h"

/* " ", U+2588, U+2580, U+2584 in UTF-8. */
static const char *const SPACE = " ";
static const char *const FULL = "\xE2\x96\x88";
static const char *const UPPER = "\xE2\x96\x80";
static const char *const LOWER = "\xE2\x96\x84";

static int in_range(int v, int n) { return v >= 0 && v < n; }

static int module_at(const uint8_t qr[], int size, int border, int x, int y) {
    /* Outside the symbol is the quiet zone, which is light. */
    if (!in_range(x - border, size) || !in_range(y - border, size)) return 0;
    return qrcodegen_getModule(qr, x - border, y - border);
}

static void write_pgm(const uint8_t qr[], int size, int border, const char *path, int scale) {
    if (scale < 1) scale = 4;
    FILE *f = fopen(path, "wb");
    if (f == NULL) return;
    const int total = size + border * 2;
    fprintf(f, "P5\n%d %d\n255\n", total * scale, total * scale);
    for (int y = 0; y < total * scale; y++) {
        for (int x = 0; x < total * scale; x++) {
            const int dark = module_at(qr, size, border, x / scale, y / scale);
            fputc(dark ? 0 : 255, f);
        }
    }
    fclose(f);
}

/*
 * Renders `text` as a QR Code into `out` (NUL terminated when there is room).
 * Returns the number of bytes the drawing needs, newlines included and the NUL
 * excluded. A return value of 0 means the text did not fit a QR Code.
 */
size_t oi_qr_unicode(const char *text, int border, char *out, size_t max) {
    if (border < 0) border = 0;
    uint8_t qr[qrcodegen_BUFFER_LEN_MAX];
    uint8_t tmp[qrcodegen_BUFFER_LEN_MAX];
    if (!qrcodegen_encodeText(text, tmp, qr, qrcodegen_Ecc_LOW, qrcodegen_VERSION_MIN,
                              qrcodegen_VERSION_MAX, qrcodegen_Mask_AUTO, true))
        return 0;

    const int size = qrcodegen_getSize(qr);
    const int total = size + border * 2;
    const int rows = (total + 1) / 2;

    const char *pgm = getenv("OI_QR_PGM");
    if (pgm != NULL && pgm[0] != '\0') write_pgm(qr, size, border, pgm, 6);

    size_t need = 0;
    for (int row = 0; row < rows; row++) {
        for (int x = 0; x < total; x++) {
            const int top = !module_at(qr, size, border, x, row * 2);
            const int bottom = !module_at(qr, size, border, x, row * 2 + 1);
            const char *glyph = top ? (bottom ? FULL : UPPER) : (bottom ? LOWER : SPACE);
            need += strlen(glyph);
            if (need + 1 <= max) strcat(out, glyph);
        }
        need += 1;
        if (need + 1 <= max) strcat(out, "\n");
    }
    return need;
}
