/* vi:set ts=8 sts=4 sw=4 noet:
 *
 * aVim session compositor.  The session parent starts this process on the
 * session pty.  This first version copies bytes to the editor and back, so
 * the screen and the keys stay the same while later work can paint the
 * Agent and the Built-In Terminal from their own processes.
 */

#ifndef AVIMCOMP_H
#define AVIMCOMP_H

int avimcomp_wanted(int argc, char **argv);
void avimcomp_run(int argc, char **argv);

#endif
