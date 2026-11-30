// SPDX-License-Identifier: GPL-2.0
/*
 * Debug only (GH-5 bisect): every PMGR power-state register named in the DT
 * (apple,pmgr-pwrstate nodes), read at the pm_test=core point (after
 * syscore_suspend, where psci would enter the firmware), printed after resume.
 * Enabled with ps_dump=1.
 */
#include <linux/io.h>
#include <linux/kernel.h>
#include <linux/moduleparam.h>
#include <linux/of.h>
#include <linux/of_address.h>
#include <linux/printk.h>
#include <linux/slab.h>

static bool ps_dump;
core_param(ps_dump, ps_dump, bool, 0644);

#define PSD_MAX 512
static struct { const char *name; void __iomem *reg; u32 pre, plat, core; } *psd;
static int psd_n;

static void psd_map(void)
{
	struct device_node *np;
	struct resource r;

	psd = kcalloc(PSD_MAX, sizeof(*psd), GFP_KERNEL);
	if (!psd)
		return;
	for_each_compatible_node(np, NULL, "apple,pmgr-pwrstate") {
		if (psd_n >= PSD_MAX)
			break;
		if (of_address_to_resource(np, 0, &r)) {
			/* T6020: the PMGR syscon parent has no ranges: its base plus the child's offset */
			struct device_node *pp = of_get_parent(np);
			struct resource pr;
			u32 off;
			int bad = !pp || of_address_to_resource(pp, 0, &pr) ||
				  of_property_read_u32_index(np, "reg", 0, &off);

			of_node_put(pp);
			if (bad)
				continue;
			r.start = pr.start + off;
		}
		psd[psd_n].reg = ioremap_np(r.start, 4);
		if (!psd[psd_n].reg)
			continue;
		psd[psd_n].name = kasprintf(GFP_KERNEL, "%s@%llx",
			of_get_property(np, "label", NULL) ?: np->name, (u64)r.start);
		psd_n++;
	}
}

void ps_dump_pre(void)
{
	int i;

	if (!ps_dump)
		return;
	if (!psd)
		psd_map();
	for (i = 0; i < psd_n; i++)
		psd[i].pre = readl(psd[i].reg);
}

void ps_dump_plat(void)
{
	int i;

	if (!ps_dump)
		return;
	for (i = 0; i < psd_n; i++)
		psd[i].plat = readl(psd[i].reg);
}

void ps_dump_core(void)
{
	int i;

	if (!ps_dump)
		return;
	for (i = 0; i < psd_n; i++)
		psd[i].core = readl(psd[i].reg);
}

void ps_dump_print(void)
{
	int i;

	if (!ps_dump)
		return;
	pr_info("PSD n=%d (name pre plat core)\n", psd_n);
	for (i = 0; i < psd_n; i++)
		pr_info("PSD %s %08x %08x %08x\n", psd[i].name, psd[i].pre, psd[i].plat, psd[i].core);
}
