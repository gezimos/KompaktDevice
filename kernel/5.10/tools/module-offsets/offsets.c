// SPDX-License-Identifier: GPL-2.0
/* Where `struct module` puts what port-meink.py rewrites: built to assembly, read as text. */
#include <linux/kbuild.h>
#include <linux/module.h>

void offsets(void)
{
	DEFINE(OFF_INIT, offsetof(struct module, init));
	DEFINE(OFF_EXIT, offsetof(struct module, exit));
	DEFINE(OFF_NAME, offsetof(struct module, name));
	DEFINE(OFF_SIZE, sizeof(struct module));
}
