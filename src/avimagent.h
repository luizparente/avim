/* vi:set ts=8 sts=4 sw=4 noet:
 *
 * aVim Agent helper.  The compositor starts this process.  It owns the
 * harness pty and emulator, and sends the rows that changed to the
 * compositor.  Keys, mouse events and resizes come back.
 *
 * The compositor uses the cell and key functions below, so that both sides
 * have the same idea of a row and of a key.
 */

#ifndef AVIMAGENT_H
#define AVIMAGENT_H

#include <stddef.h>

/* The colors of a helper panel where a program sets none. */
#define AVIM_CELL_FG 0xf0f0f0U
#define AVIM_CELL_BG 0x16181dU

#define AVIM_CELL_TEXT 24

#define AVIM_ATTR_BOLD	    1
#define AVIM_ATTR_ITALIC    2
#define AVIM_ATTR_UNDERLINE 4
#define AVIM_ATTR_STRIKE    8

/*
 * One screen cell.  The colors are final: reverse, faint and concealed text
 * is already worked out.  "width" is 2 for the first half of a wide
 * character and 0 for its second half.  All bytes are set, cells can be
 * compared with memcmp().
 */
typedef struct
{
    char	    text[AVIM_CELL_TEXT];   /* not NUL terminated */
    unsigned int    fg;
    unsigned int    bg;
    unsigned char   len;		    /* bytes in "text" */
    unsigned char   width;
    unsigned char   attr;
    unsigned char   dim;		    /* only used by the compositor */
} avim_cell_T;

/* What avim_key_token() found. */
#define AVIM_TOK_TEXT	    1	/* printable bytes */
#define AVIM_TOK_CTRL	    2	/* one control character */
#define AVIM_TOK_ESC	    3	/* the Escape key */
#define AVIM_TOK_KEY	    4	/* an escape sequence of a key, Alt-x */
#define AVIM_TOK_MOUSE	    5
#define AVIM_TOK_FOCUS	    6	/* the terminal got or lost the focus */
#define AVIM_TOK_PASTE	    7	/* start or end of a bracketed paste */
#define AVIM_TOK_REPLY	    8	/* an answer of the terminal, not a key */

int avimagent_wanted(int argc, char **argv);
void avimagent_run(int argc, char **argv);

void avim_cell_blank(avim_cell_T *cell);
void avim_row_decode(const char *s, avim_cell_T *cells, int cols);
int avim_key_token(const unsigned char *p, int n, int *type);
int avim_key_decode(const unsigned char *p, int n, int *code, int *mod);

#endif
