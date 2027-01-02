/* vi:set ts=8 sts=4 sw=4 et:
 *
 * aVim remote server.  The session parent starts this process for
 * ":startserver".  It serves a web page to a phone or another computer in the
 * local network, and connects that page to the agents of the sessions.
 */

#ifndef AVIMSERVER_H
#define AVIMSERVER_H

/* The modules in a row of the largest QR code. */
#define QR_MAX 41

int avimserver_wanted(int argc, char **argv);
void avimserver_run(const char *exe);

int avim_qr_make(const char *text, unsigned char *out);

#endif
