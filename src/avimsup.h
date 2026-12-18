/* vi:set ts=8 sts=4 sw=4 noet:
 *
 * aVim session parent.  Included from main.c.  The parent does not use Vim
 * state: it is entered before the terminal is taken.
 */

#ifndef AVIMSUP_H
#define AVIMSUP_H

void avimsup_maybe_run(int argc, char **argv);
void avimsup_strip(int *argc, char ***argvp);

#endif
