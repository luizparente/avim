/* vi:set ts=8 sts=4 sw=4 et:
 *
 * aVim: the preview of Markdown, Mermaid and HTML files.  The editor starts this
 * process for ":preview".  It serves the preview to a browser on this computer.
 */

#ifndef AVIMPREVIEW_H
#define AVIMPREVIEW_H

int avimpreview_wanted(int argc, char **argv);
void avimpreview_run(const char *exe);

#endif
