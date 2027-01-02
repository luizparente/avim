/* vi:set ts=8 sts=4 sw=4 et:
 *
 * aVim: a QR code of a short text, for the link of the remote server.
 *
 * Only what that needs: bytes, versions 1 to 6, the lowest error correction
 * level.  The link is on a screen, where nothing is dirty or torn, and a small
 * code is easier to point a phone at.
 */

#include "avimserver.h"

#include <stdlib.h>
#include <string.h>

/* For each version: all code words, and how they are divided. */
static const struct
{
    int total;
    int check;      /* error correction words in a block */
    int blocks;
} qr_version[] = {
    {26, 7, 1}, {44, 10, 1}, {70, 15, 1}, {100, 20, 1}, {134, 26, 1},
    {172, 18, 2}
};

#define QR_WORDS 172

typedef struct
{
    int           size;
    unsigned char dark[QR_MAX][QR_MAX];
    unsigned char fixed[QR_MAX][QR_MAX];    /* not data */
} qr_T;

/* Multiply in the field of the code, modulo x^8 + x^4 + x^3 + x^2 + 1. */
    static int
qr_mul(int a, int b)
{
    int r = 0;

    for (; b > 0; b >>= 1)
    {
        if (b & 1)
            r ^= a;
        a <<= 1;
        if (a & 0x100)
            a ^= 0x11d;
    }
    return r;
}

/* The "n" error correction words of "data". */
    static void
qr_check(const unsigned char *data, int len, unsigned char *out, int n)
{
    unsigned char gen[32];
    int i, k, root = 1;

    memset(gen, 0, sizeof gen);
    gen[n - 1] = 1;
    for (i = 0; i < n; ++i)
    {
        for (k = 0; k < n; ++k)
        {
            gen[k] = (unsigned char)qr_mul(gen[k], root);
            if (k + 1 < n)
                gen[k] ^= gen[k + 1];
        }
        root = qr_mul(root, 2);
    }
    memset(out, 0, (size_t)n);
    for (i = 0; i < len; ++i)
    {
        int factor = data[i] ^ out[0];

        memmove(out, out + 1, (size_t)n - 1);
        out[n - 1] = 0;
        for (k = 0; k < n; ++k)
            out[k] ^= (unsigned char)qr_mul(gen[k], factor);
    }
}

    static void
qr_set(qr_T *q, int row, int col, int dark)
{
    if (row < 0 || col < 0 || row >= q->size || col >= q->size)
        return;
    q->dark[row][col] = (unsigned char)(dark != 0);
    q->fixed[row][col] = 1;
}

/* One of the three large squares, with the light border around it. */
    static void
qr_finder(qr_T *q, int row, int col)
{
    int r, c;

    for (r = -4; r <= 4; ++r)
        for (c = -4; c <= 4; ++c)
        {
            int d = abs(r) > abs(c) ? abs(r) : abs(c);

            qr_set(q, row + r, col + c, d != 2 && d != 4);
        }
}

/* The level and the mask, twice. */
    static void
qr_format(qr_T *q, int mask)
{
    int data = 1 << 3 | mask;       /* 1 is level L */
    int rem = data, bits, i, n = q->size;

    for (i = 0; i < 10; ++i)
        rem = (rem << 1) ^ ((rem >> 9) * 0x537);
    bits = (data << 10 | rem) ^ 0x5412;
#define BIT(i) ((bits >> (i)) & 1)
    for (i = 0; i <= 5; ++i)
        qr_set(q, i, 8, BIT(i));
    qr_set(q, 7, 8, BIT(6));
    qr_set(q, 8, 8, BIT(7));
    qr_set(q, 8, 7, BIT(8));
    for (i = 9; i < 15; ++i)
        qr_set(q, 8, 14 - i, BIT(i));
    for (i = 0; i < 8; ++i)
        qr_set(q, 8, n - 1 - i, BIT(i));
    for (i = 8; i < 15; ++i)
        qr_set(q, n - 15 + i, 8, BIT(i));
#undef BIT
    qr_set(q, n - 8, 8, 1);
}

    static int
qr_masked(int mask, int r, int c)
{
    switch (mask)
    {
        case 0: return (r + c) % 2 == 0;
        case 1: return r % 2 == 0;
        case 2: return c % 3 == 0;
        case 3: return (r + c) % 3 == 0;
        case 4: return (r / 2 + c / 3) % 2 == 0;
        case 5: return r * c % 2 + r * c % 3 == 0;
        case 6: return (r * c % 2 + r * c % 3) % 2 == 0;
        default: return ((r + c) % 2 + r * c % 3) % 2 == 0;
    }
}

    static void
qr_mask(qr_T *q, int mask)
{
    int r, c;

    for (r = 0; r < q->size; ++r)
        for (c = 0; c < q->size; ++c)
            if (!q->fixed[r][c] && qr_masked(mask, r, c))
                q->dark[r][c] ^= 1;
}

/* How hard the code is to read: the lowest is the best mask. */
    static long
qr_penalty(const qr_T *q)
{
    static const unsigned char finder[2][11] = {
        {1, 0, 1, 1, 1, 0, 1, 0, 0, 0, 0}, {0, 0, 0, 0, 1, 0, 1, 1, 1, 0, 1}
    };
    int n = q->size;
    long sum = 0, dark = 0;
    int r, c, i, k, way;

#define AT(way, a, b) ((way) ? q->dark[b][a] : q->dark[a][b])
    for (way = 0; way < 2; ++way)
        for (r = 0; r < n; ++r)
        {
            int run = 1;

            for (c = 1; c <= n; ++c)
            {
                if (c < n && AT(way, r, c) == AT(way, r, c - 1))
                {
                    ++run;
                    continue;
                }
                if (run >= 5)
                    sum += run - 2;
                run = 1;
            }
            for (c = 0; c + 11 <= n; ++c)
                for (k = 0; k < 2; ++k)
                {
                    for (i = 0; i < 11; ++i)
                        if (AT(way, r, c + i) != finder[k][i])
                            break;
                    if (i == 11)
                        sum += 40;
                }
        }
#undef AT
    for (r = 0; r < n; ++r)
        for (c = 0; c < n; ++c)
        {
            dark += q->dark[r][c];
            if (r > 0 && c > 0 && q->dark[r][c] == q->dark[r - 1][c]
                    && q->dark[r][c] == q->dark[r][c - 1]
                    && q->dark[r][c] == q->dark[r - 1][c - 1])
                sum += 3;
        }
    k = (int)(labs(dark * 20 - (long)n * n * 10) / ((long)n * n));
    return sum + k * 10;
}

/*
 * Make the code of "text".  "out" gets one byte for each module, row by row,
 * 1 is dark.  Returns the number of modules in a row, 0 when "text" is too
 * long.
 */
    int
avim_qr_make(const char *text, unsigned char *out)
{
    static qr_T q, best;
    unsigned char words[QR_WORDS], data[QR_WORDS], check[2][32];
    int len = (int)strlen(text);
    int v, i, k, mask, bit, right, room = 0, n = 0;
    long low = -1;

    for (v = 0; v < 6; ++v)
    {
        room = qr_version[v].total
                            - qr_version[v].check * qr_version[v].blocks;
        if (len + 2 <= room)
            break;
    }
    if (v == 6)
        return 0;

    /* The text: four bits for the mode, eight for the length. */
    memset(data, 0, sizeof data);
    data[0] = (unsigned char)(0x40 | len >> 4);
    data[1] = (unsigned char)(len << 4);
    for (i = 0; i < len; ++i)
    {
        data[i + 1] |= (unsigned char)((unsigned char)text[i] >> 4);
        data[i + 2] = (unsigned char)((unsigned char)text[i] << 4);
    }
    for (i = len + 2, k = 0; i < room; ++i, ++k)
        data[i] = k % 2 == 0 ? 0xec : 0x11;

    /* The blocks take turns. */
    {
        int blocks = qr_version[v].blocks;
        int each = room / blocks;

        for (k = 0; k < blocks; ++k)
            qr_check(data + k * each, each, check[k], qr_version[v].check);
        for (i = 0; i < each; ++i)
            for (k = 0; k < blocks; ++k)
                words[n++] = data[k * each + i];
        for (i = 0; i < qr_version[v].check; ++i)
            for (k = 0; k < blocks; ++k)
                words[n++] = check[k][i];
    }

    memset(&q, 0, sizeof q);
    q.size = 21 + 4 * v;
    for (i = 0; i < q.size; ++i)
    {
        qr_set(&q, 6, i, i % 2 == 0);
        qr_set(&q, i, 6, i % 2 == 0);
    }
    qr_finder(&q, 3, 3);
    qr_finder(&q, 3, q.size - 4);
    qr_finder(&q, q.size - 4, 3);
    if (v > 0)
        for (i = -2; i <= 2; ++i)
            for (k = -2; k <= 2; ++k)
                qr_set(&q, q.size - 7 + i, q.size - 7 + k,
                        (abs(i) > abs(k) ? abs(i) : abs(k)) != 1);
    qr_format(&q, 0);

    /* Up and down in columns of two, from the right. */
    bit = 0;
    for (right = q.size - 1; right >= 1; right -= 2)
    {
        if (right == 6)
            right = 5;
        for (i = 0; i < q.size; ++i)
            for (k = 0; k < 2; ++k)
            {
                int col = right - k;
                int row = ((right + 1) & 2) == 0 ? q.size - 1 - i : i;

                if (!q.fixed[row][col] && bit < n * 8)
                {
                    q.dark[row][col] = (words[bit >> 3] >> (7 - (bit & 7))) & 1;
                    ++bit;
                }
            }
    }

    for (mask = 0; mask < 8; ++mask)
    {
        long p;

        qr_format(&q, mask);
        qr_mask(&q, mask);
        p = qr_penalty(&q);
        if (low < 0 || p < low)
        {
            low = p;
            best = q;
        }
        qr_mask(&q, mask);
    }
    for (i = 0; i < best.size; ++i)
        memcpy(out + i * best.size, best.dark[i], (size_t)best.size);
    return best.size;
}
