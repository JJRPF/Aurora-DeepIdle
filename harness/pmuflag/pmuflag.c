// SPDX-License-Identifier: GPL-2.0
/*
 * GH-5: set (or read) one byte of the Apple PMU scratch through the kernel's nvmem API.
 * apple-spmi-nvmem exports the PMU with sysfs_read_only, so bootbin.sh can no longer set the
 * one-shot test-boot flag (0x6010 = 0xa5) through sysfs. Load, check the log, unload:
 *   insmod pmuflag.ko value=0xa5    (value=-1: read only)
 */
#include <linux/module.h>
#include <linux/device.h>
#include <linux/nvmem-consumer.h>
#include <linux/string.h>

static int value = -1;
module_param(value, int, 0444);
static unsigned int offset = 0x6010;
module_param(offset, uint, 0444);

static int match_pmu(struct device *dev, const void *data)
{
	/* The PMU at SPMI address 0-0b (its spmi_nvmemN number changes from boot to boot). */
	return dev->parent && !strcmp(dev_name(dev->parent), "0-0b");
}

static int __init pmuflag_init(void)
{
	struct nvmem_device *nv = nvmem_device_find(NULL, match_pmu);
	u8 before = 0, after = 0, v;
	int ret;

	if (IS_ERR_OR_NULL(nv)) {
		pr_err("pmuflag: PMU nvmem (0-0b) not found\n");
		return -ENODEV;
	}
	ret = nvmem_device_read(nv, offset, 1, &before);
	if (ret != 1)
		goto out;
	if (value >= 0 && value <= 0xff) {
		v = value;
		ret = nvmem_device_write(nv, offset, 1, &v);
		if (ret != 1)
			goto out;
	}
	ret = nvmem_device_read(nv, offset, 1, &after);
	if (ret != 1)
		goto out;
	pr_info("pmuflag: %s 0x%x: 0x%02x -> 0x%02x\n", nvmem_dev_name(nv),
		offset, before, after);
	ret = 0;
out:
	nvmem_device_put(nv);
	if (ret < 0)
		pr_err("pmuflag: access at 0x%x failed: %d\n", offset, ret);
	return ret < 0 ? ret : 0;
}

static void __exit pmuflag_exit(void) { }

module_init(pmuflag_init);
module_exit(pmuflag_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("GH-5: one-shot PMU scratch byte write");
