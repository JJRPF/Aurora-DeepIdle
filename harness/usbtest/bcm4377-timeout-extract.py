import sys
src=open(sys.argv[1]).read()
def fn(sig):
    i=src.index('\n'+sig+'\n{')
    j=src.index('\n}\n',i)+3
    return src[i:j]
open(sys.argv[2],'w').write(fn('static void bcm4377_hci_reset(struct hci_dev *hdev)')+fn('static int bcm4377_recover_power_lost(struct bcm4377_data *bcm4377, bool pci_locked)'))
