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
#include <linux/delay.h>

/*
 * The platform snapshot also goes to the T602x PMU scratch, which survives a panic: 0x6040.. one bit
 * per domain (actual state nonzero), in DT order, 0x603e = count (low byte), 0x603f = 0x5d when written.
 * Raw SPMI writes to the PMU (USID 0xb), as the port's pm_crumb.
 */
static void __iomem *psd_spmi;

static void psd_pmu_write(u16 reg, const u8 *v, int len)
{
	void __iomem *b = psd_spmi;
	u32 data = 0;
	int i;

	if (!b)
		return;
	for (i = 0; i < 1000 && !(readl(b) & BIT(8)); i++)
		udelay(5);
	if (i == 1000)
		return;
	for (i = 0; i < 16 && !(readl(b) & BIT(24)); i++)
		readl(b + 8);
	writel(((u32)reg << 16) | BIT(15) | (0xb << 8) | 0x30 | (len - 1), b + 4);
	for (i = 0; i < len; i++)
		data |= (u32)v[i] << (8 * i);
	writel(data, b + 4);
	for (i = 0; i < 1000; i++) {
		if (!(readl(b) & BIT(24))) {
			readl(b + 8);
			writel(1, b + 0x80);
			readl(b + 0x80);
			return;
		}
		udelay(5);
	}
}

static bool ps_dump;
core_param(ps_dump, ps_dump, bool, 0644);

#define PSD_MAX 512
static struct { const char *name; void __iomem *reg; u32 pre, plat, core; } *psd;
static int psd_n;

/* B25: more than PMGR: mailbox A2I/I2A control, each ASC's CPU_CONTROL (mailbox - 0x8000 + 0x44), DART words. */
#define MSD_MAX 2048
static struct { const char *name; void __iomem *reg, *ps[8]; int nps; u32 pre, core; } *msd;
static int msd_n;

/* The PS registers of @np's apple,pmgr-pwrstate power domains (other domain kinds, e.g. PMP report
 * entries, are not registers: skipped). Returns how many were mapped into @ps (at most 8). */
static int msd_ps(struct device_node *np, void __iomem **ps)
{
	struct device_node *pd, *pp;
	struct resource r, pr;
	int i, n = 0;
	u32 off;

	for (i = 0; n < 8 && (pd = of_parse_phandle(np, "power-domains", i)); i++) {
		void __iomem *p = NULL;

		if (of_device_is_compatible(pd, "apple,pmgr-pwrstate") ||
		    of_device_is_compatible(pd, "apple,t6020-pmgr-pwrstate")) {
			if (!of_address_to_resource(pd, 0, &r)) {
				if (!(r.start & 3))
					p = ioremap_np(r.start, 4);
			} else {
				pp = of_get_parent(pd);
				if (pp && !of_address_to_resource(pp, 0, &pr) &&
				    !of_property_read_u32_index(pd, "reg", 0, &off) && !(off & 3))
					p = ioremap_np(pr.start + off, 4);
				of_node_put(pp);
			}
		}
		of_node_put(pd);
		if (p)
			ps[n++] = p;
	}
	return n;
}

/* Reading a block whose domain is off is an SError: only when its PS reads fully on. */
static u32 msd_read(int i)
{
	int j;

	for (j = 0; j < msd[i].nps; j++)
		if (((readl(msd[i].ps[j]) >> 4) & 0xf) != 0xf)
			return 0xdeadd00d;
	return readl(msd[i].reg);
}

static void msd_add(const char *what, struct device_node *np, phys_addr_t pa)
{
	if (msd_n >= MSD_MAX)
		return;
	/* no PMGR domain to check: not read at all */
	msd[msd_n].nps = msd_ps(np, msd[msd_n].ps);
	if (!msd[msd_n].nps)
		return;
	msd[msd_n].reg = ioremap_np(pa, 4);
	if (!msd[msd_n].reg)
		return;
	msd[msd_n].name = kasprintf(GFP_KERNEL, "%s:%pOFn@%llx", what, np, (u64)pa);
	msd_n++;
}

static void msd_map(void)
{
	struct device_node *np;
	struct resource r;
	int i;

	msd = kcalloc(MSD_MAX, sizeof(*msd), GFP_KERNEL);
	if (!msd)
		return;
	for_each_compatible_node(np, NULL, "apple,asc-mailbox-v4") {
		if (of_address_to_resource(np, 0, &r))
			continue;
		msd_add("a2i", np, r.start + 0x110);
		msd_add("i2a", np, r.start + 0x114);
	}
	for_each_node_with_property(np, "reg-names") {
		int idx = of_property_match_string(np, "reg-names", "asc");

		if (idx < 0)
			idx = of_property_match_string(np, "reg-names", "coproc");
		if (idx < 0 || !of_device_is_available(np) || of_address_to_resource(np, idx, &r))
			continue;
		msd_add("cpu", np, r.start + 0x44);
	}
	for_each_node_with_property(np, "#iommu-cells") {
		if (!of_device_is_available(np) || of_address_to_resource(np, 0, &r))
			continue;
		for (i = 0; i < 0x40; i += 4)
			msd_add("dart", np, r.start + i);
		for (i = 0x100; i < 0x110; i += 4)
			msd_add("dart", np, r.start + i);
	}
}

static void psd_map(void)
{
	struct device_node *np;
	struct resource r;

	np = of_find_node_by_path("/soc/spmi@29e114000");
	if (np && of_device_is_compatible(np, "apple,t6020-spmi"))
		psd_spmi = of_iomap(np, 0);
	of_node_put(np);

	msd_map();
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
	for (i = 0; i < msd_n; i++)
		msd[i].pre = msd_read(i);
}

void ps_dump_plat(void)
{
	int i;

	if (!ps_dump)
		return;
	u8 bits[PSD_MAX / 8] = {}, v[2];

	for (i = 0; i < psd_n; i++) {
		psd[i].plat = readl(psd[i].reg);
		if (psd[i].plat & 0xf0)
			bits[i / 8] |= BIT(i % 8);
	}
	for (i = 0; i < DIV_ROUND_UP(psd_n, 8); i += 4)
		psd_pmu_write(0x6040 + i, &bits[i], min(4, DIV_ROUND_UP(psd_n, 8) - i));
	v[0] = psd_n;
	v[1] = 0x5d;
	psd_pmu_write(0x603e, v, 2);
}

void ps_dump_core(void)
{
	int i;

	if (!ps_dump)
		return;
	for (i = 0; i < psd_n; i++)
		psd[i].core = readl(psd[i].reg);
	for (i = 0; i < msd_n; i++)
		msd[i].core = msd_read(i);
}

void ps_dump_print(void)
{
	int i;

	if (!ps_dump)
		return;
	pr_info("PSD n=%d (name pre plat core)\n", psd_n);
	for (i = 0; i < psd_n; i++)
		pr_info("PSD %s %08x %08x %08x\n", psd[i].name, psd[i].pre, psd[i].plat, psd[i].core);
	for (i = 0; i < msd_n; i++)
		pr_info("MSD %s %08x %08x\n", msd[i].name, msd[i].pre, msd[i].core);
}
