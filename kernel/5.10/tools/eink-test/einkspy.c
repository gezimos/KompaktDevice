// SPDX-License-Identifier: GPL-2.0
/*
 * Test only: records every SPI transfer to the e-ink panel (spi:wd043wc5)
 * with its length, first bytes and CRC, from a kretprobe on spi_sync().
 * /sys/kernel/debug/einkspy/log reads the records; writing a name to
 * /sys/kernel/debug/einkspy/mark puts a step marker between them; count is
 * the number of records so far.
 */

#include <linux/module.h>
#include <linux/kprobes.h>
#include <linux/spi/spi.h>
#include <linux/debugfs.h>
#include <linux/seq_file.h>
#include <linux/vmalloc.h>
#include <linux/crc32.h>
#include <linux/ktime.h>
#include <linux/uaccess.h>

MODULE_DESCRIPTION("e-ink SPI recorder for display tests");
MODULE_LICENSE("GPL");

#define RECS    (1 << 16)
#define HEAD    10
#define MARK    32

struct rec {
    u64 ns;
    u32 len, crc;
    char dir;                           /* w, r, or m for a marker */
    u8 head[HEAD];
    char mark[MARK];
};

static struct rec *recs;
static unsigned int nrecs, dropped;
static DEFINE_SPINLOCK(lock);

static struct rec *rec_new(char dir)
{
    struct rec *r = NULL;

    if (nrecs < RECS) {
        r = &recs[nrecs++];
        memset(r, 0, sizeof(*r));
        r->ns = ktime_get_ns();
        r->dir = dir;
    } else {
        dropped++;
    }
    return r;
}

static void rec_buf(char dir, const void *buf, unsigned int len)
{
    unsigned long flags;
    struct rec *r;
    u32 crc = crc32_le(0, buf, len);

    spin_lock_irqsave(&lock, flags);
    r = rec_new(dir);
    if (r) {
        r->len = len;
        r->crc = crc;
        memcpy(r->head, buf, min_t(unsigned int, len, HEAD));
    }
    spin_unlock_irqrestore(&lock, flags);
}

static bool is_panel(struct spi_device *spi)
{
    return spi && !strcmp(spi->modalias, "wd043wc5");
}

static int entry(struct kretprobe_instance *ri, struct pt_regs *regs)
{
    struct spi_device *spi = (struct spi_device *)regs->regs[0];
    struct spi_message *msg = (struct spi_message *)regs->regs[1];
    struct spi_transfer *t;

    if (!is_panel(spi))
        return 1;
    *(struct spi_message **)ri->data = msg;
    list_for_each_entry(t, &msg->transfers, transfer_list)
        if (t->tx_buf && t->len)
            rec_buf('w', t->tx_buf, t->len);
    return 0;
}

static int ret(struct kretprobe_instance *ri, struct pt_regs *regs)
{
    struct spi_message *msg = *(struct spi_message **)ri->data;
    struct spi_transfer *t;

    if (regs_return_value(regs))
        return 0;
    list_for_each_entry(t, &msg->transfers, transfer_list)
        if (t->rx_buf && t->len)
            rec_buf('r', t->rx_buf, t->len);
    return 0;
}

static struct kretprobe probe = {
    .kp.symbol_name = "spi_sync",
    .entry_handler = entry,
    .handler = ret,
    .data_size = sizeof(struct spi_message *),
    .maxactive = 8,
};

static int log_show(struct seq_file *m, void *v)
{
    unsigned int i, j, n;

    spin_lock_irq(&lock);
    n = nrecs;
    spin_unlock_irq(&lock);
    seq_printf(m, "# records %u dropped %u\n", n, dropped);
    for (i = 0; i < n; i++) {
        const struct rec *r = &recs[i];

        if (r->dir == 'm') {
            seq_printf(m, "%llu m %s\n", r->ns / 1000, r->mark);
            continue;
        }
        seq_printf(m, "%llu %c %u %08x ", r->ns / 1000, r->dir, r->len, r->crc);
        for (j = 0; j < min_t(unsigned int, r->len, HEAD); j++)
            seq_printf(m, "%02x", r->head[j]);
        seq_putc(m, '\n');
    }
    return 0;
}
DEFINE_SHOW_ATTRIBUTE(log);

static ssize_t mark_write(struct file *f, const char __user *ubuf, size_t len, loff_t *pos)
{
    char name[MARK] = {};
    struct rec *r;

    if (copy_from_user(name, ubuf, min_t(size_t, len, MARK - 1)))
        return -EFAULT;
    strim(name);
    spin_lock_irq(&lock);
    r = rec_new('m');
    if (r)
        strscpy(r->mark, name, MARK);
    spin_unlock_irq(&lock);
    return len;
}

static const struct file_operations mark_fops = {
    .write = mark_write,
};

static struct dentry *dir;

static int __init spy_init(void)
{
    int err;

    recs = vmalloc(RECS * sizeof(*recs));
    if (!recs)
        return -ENOMEM;
    err = register_kretprobe(&probe);
    if (err) {
        vfree(recs);
        return err;
    }
    dir = debugfs_create_dir("einkspy", NULL);
    debugfs_create_file("log", 0400, dir, NULL, &log_fops);
    debugfs_create_file("mark", 0200, dir, NULL, &mark_fops);
    debugfs_create_u32("count", 0400, dir, &nrecs);
    return 0;
}

static void __exit spy_exit(void)
{
    debugfs_remove_recursive(dir);
    unregister_kretprobe(&probe);
    vfree(recs);
}

module_init(spy_init);
module_exit(spy_exit);
