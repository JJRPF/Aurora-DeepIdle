#include <stdio.h>
#include <stdbool.h>
#include <assert.h>
#include <string.h>
#define READ_ONCE(x) (x)
#define WRITE_ONCE(x,v) ((x)=(v))
#define HCI_SETUP 1
#define HCI_UP 0
struct work_struct { int pending, running; };
static bool work_pending(struct work_struct *w) { return w->pending; }
static unsigned int work_busy(struct work_struct *w) { return w->pending || w->running; }
struct hci_dev { unsigned long flags; bool setup; };
struct bcm4377_data { struct hci_dev *hdev; struct work_struct power_lost_work; bool power_lost_booting, reset_with_pci_lock; };
static struct bcm4377_data B; static struct hci_dev H;
static int rebinds, boot_ret, resume_timeout;
static void *hci_get_drvdata(struct hci_dev *h) { return &B; }
static bool hci_dev_test_flag(struct hci_dev *h, int f) { return h->setup; }
static bool test_bit(int b, unsigned long *f) { return *f & 1; }
static void bcm4377_queue_rebind(struct bcm4377_data *b, const char *why) { rebinds++; }
static void bt_dev_warn(struct hci_dev *h, const char *f, ...) {}
static void bt_dev_err(struct hci_dev *h, const char *f, ...) {}
static void bt_dev_info(struct hci_dev *h, const char *f, ...) {}
static void hci_req_sync_lock(struct hci_dev *h) {}
static void hci_req_sync_unlock(struct hci_dev *h) {}
static void bcm4377_hci_reset(struct hci_dev *hdev);
/* A command times out while the firmware boots (the C104 race). */
static int boot_timeout;
static int hci_reset_dev_sync(struct hci_dev *h) { if (boot_timeout) bcm4377_hci_reset(h); return boot_ret; }
/* hci_resume_sync() ignores the event-mask status: a timeout there still returns 0. */
static int hci_resume_dev(struct hci_dev *h) { if (resume_timeout) bcm4377_hci_reset(h); return 0; }
#include "fns.c"
static void reset(void) { memset(&B,0,sizeof B); memset(&H,0,sizeof H); B.hdev=&H; H.flags=1; rebinds=boot_ret=resume_timeout=boot_timeout=0; }
static void run_work(bool pci_locked) { B.power_lost_work.pending=0; B.power_lost_work.running=1; bcm4377_recover_power_lost(&B, pci_locked); B.power_lost_work.running=0; }
int main(void) {
	reset(); run_work(false); assert(rebinds==0); puts("healthy resume: 0 rebinds");
	reset(); B.power_lost_work.pending=1; bcm4377_hci_reset(&H); assert(rebinds==0); puts("timeout while the work is queued: 0 rebinds");
	reset(); boot_timeout=1; run_work(false); assert(rebinds==0); puts("timeout during the firmware boot, boot OK: 0 rebinds");
	reset(); resume_timeout=1; run_work(false); assert(rebinds==1); puts("timeout during hci_resume_dev after the boot (review case): 1 rebind");
	reset(); boot_timeout=1; boot_ret=-110; run_work(false); assert(rebinds==1); puts("timeout during a failed boot, workqueue: 1 rebind (from the work)");
	reset(); boot_ret=-110; run_work(true); assert(rebinds==0); puts("failed boot under the PCI device lock: 0 rebinds (as before)");
	reset(); bcm4377_hci_reset(&H); assert(rebinds==1); puts("timeout with no post-sleep work: 1 rebind");
	reset(); H.setup=true; bcm4377_hci_reset(&H); assert(rebinds==0); puts("timeout during setup: 0 rebinds");
	return 0;
}
