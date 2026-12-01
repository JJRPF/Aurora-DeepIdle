// SPDX-License-Identifier: GPL-2.0
/* GH-5 B26: read psdump's MSD registers one at a time on a live system, announcing each first,
 * so a read that hangs the fabric is named on netconsole. which=1 mailboxes, 2 CPU_CONTROL, 4 DARTs. */
#include <linux/module.h>
#include <linux/of.h>
#include <linux/of_address.h>
#include <linux/io.h>
#include <linux/delay.h>

static int which = 7;
module_param(which, int, 0444);
static int delay_ms = 30;
module_param(delay_ms, int, 0444);
static int all_domains;	/* 1: require every power domain on, not just the first */
module_param(all_domains, int, 0444);

static int pd_state(struct device_node *np, int idx)
{
	struct device_node *pd = of_parse_phandle(np, "power-domains", idx), *pp;
	struct resource r, pr;
	void __iomem *ps = NULL;
	u32 off, v;

	if (!pd)
		return -ENOENT;
	if (!of_address_to_resource(pd, 0, &r)) {
		ps = ioremap_np(r.start, 4);
	} else {
		pp = of_get_parent(pd);
		if (pp && !of_address_to_resource(pp, 0, &pr) &&
		    !of_property_read_u32_index(pd, "reg", 0, &off))
			ps = ioremap_np(pr.start + off, 4);
		of_node_put(pp);
	}
	of_node_put(pd);
	if (!ps)
		return -ENODEV;
	v = readl(ps);
	iounmap(ps);
	return (v >> 4) & 0xf;
}

static int n_ok, n_skip;

static void probe(const char *what, struct device_node *np, phys_addr_t pa)
{
	void __iomem *reg;
	int i, s, first = pd_state(np, 0);
	u32 v;

	if (first < 0) {
		n_skip++;
		return;
	}
	if (first != 0xf) {
		pr_info("msdprobe: skip %s %pOF @%llx: pd0 state %x\n", what, np, (u64)pa, first);
		n_skip++;
		return;
	}
	for (i = 1; ; i++) {
		s = pd_state(np, i);
		if (s < 0)
			break;
		if (s != 0xf) {
			pr_info("msdprobe: NOTE %s %pOF: pd%d state %x (pd0 on)\n", what, np, i, s);
			if (all_domains) {
				n_skip++;
				return;
			}
		}
	}
	reg = ioremap_np(pa, 4);
	if (!reg)
		return;
	pr_emerg("msdprobe: reading %s %pOF @%llx\n", what, np, (u64)pa);
	msleep(delay_ms);
	v = readl(reg);
	pr_info("msdprobe:   = %08x\n", v);
	iounmap(reg);
	n_ok++;
}

static int __init msdprobe_init(void)
{
	struct device_node *np;
	struct resource r;
	int i;

	pr_emerg("msdprobe: start which=%d all_domains=%d\n", which, all_domains);
	if (which & 1)
		for_each_compatible_node(np, NULL, "apple,asc-mailbox-v4") {
			if (of_address_to_resource(np, 0, &r))
				continue;
			probe("a2i", np, r.start + 0x110);
			probe("i2a", np, r.start + 0x114);
		}
	if (which & 2)
		for_each_node_with_property(np, "reg-names") {
			int idx = of_property_match_string(np, "reg-names", "asc");

			if (idx < 0)
				idx = of_property_match_string(np, "reg-names", "coproc");
			if (idx < 0 || !of_device_is_available(np) || of_address_to_resource(np, idx, &r))
				continue;
			probe("cpu", np, r.start + 0x44);
		}
	if (which & 4)
		for_each_node_with_property(np, "#iommu-cells") {
			if (!of_device_is_available(np) || of_address_to_resource(np, 0, &r))
				continue;
			for (i = 0; i < 0x40; i += 4)
				probe("dart", np, r.start + i);
			for (i = 0x100; i < 0x110; i += 4)
				probe("dart", np, r.start + i);
		}
	pr_emerg("msdprobe: done, %d read, %d skipped\n", n_ok, n_skip);
	return -EAGAIN;	/* nothing to keep loaded */
}
module_init(msdprobe_init);
MODULE_LICENSE("GPL");
