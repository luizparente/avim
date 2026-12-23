/* vi:set ts=8 sts=4 sw=4 noet:
 *
 * aVim Agent helper.  The compositor starts this process.  It owns the
 * harness pty and emulator, and sends cell rows to the compositor.
 */

#ifndef AVIMAGENT_H
#define AVIMAGENT_H

int avimagent_wanted(int argc, char **argv);
void avimagent_run(int argc, char **argv);

#endif
