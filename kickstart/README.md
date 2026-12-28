# Fedora Indestructible - Kickstart templates


| File | Use |
|------|-----|
| `desktop-kickstart.ks` | Real Desktop template for the two-USB method in the Desktop guide |
| `server-kickstart.ks` | Real Server template for the two-USB method in the Server guide |
| `desktop-luks-kickstart.ks` | Real Desktop LUKS2 FDE template for the two-USB method in the [FDE guide](../guides/DESKTOP-LUKS.md) |
| `desktop-kickstart-example.ks` | Desktop example, can be deployed on VM for testing purposes |
| `server-kickstart-example.ks` | Server example, can be deployed on VM for testing purposes |
| `desktop-luks-kickstart-example.ks` | Desktop LUKS2 example, can be deployed on VM for testing purposes |

## Test in a libvirt/QEMU VM

The `-example.ks` files target `/dev/disk/by-id/virtio-fedora-disk`. That
guest path only exists if the virtual disk carries that serial, so setting
it in the domain XML is mandatory (without it, `ignoredisk` cannot resolve
the disk and the install stops).

Simulate the second USB (labelled `KS`) with an ISO instead of a stick:

```bash
mkdir -p /tmp/ks-iso
cp kickstart/desktop-kickstart-example.ks /tmp/ks-iso/desktop-kickstart.ks
xorriso -as mkisofs -V KS -J -R -o /tmp/desktop-ks.iso /tmp/ks-iso
qemu-img create -f qcow2 /tmp/fedora-indestructible-test.qcow2 40G
```

For Server, copy `server-kickstart-example.ks` as `server-kickstart.ks` and
output `server-ks.iso` the same way.

Minimal domain XML (`test.xml`); adjust ISO and image paths:

```xml
<domain type='qemu'>
  <name>indestructible-test</name>
  <memory unit='MiB'>8192</memory>
  <vcpu>4</vcpu>
  <os firmware='efi'>
    <type arch='x86_64' machine='q35'>hvm</type>
    <loader readonly='yes' type='pflash' format='qcow2'>/usr/share/edk2/ovmf/OVMF_CODE_4M.secboot.qcow2</loader>
    <nvram template='/usr/share/edk2/ovmf/OVMF_VARS_4M.secboot.qcow2' templateFormat='qcow2' format='qcow2'>/var/lib/libvirt/qemu/nvram/indestructible-test_VARS.qcow2</nvram>
    <smbios mode='sysinfo'/>
  </os>
  <features><smm state='on'/></features>
  <devices>
    <disk type='file' device='disk'>
      <driver name='qemu' type='qcow2'/>
      <source file='/tmp/fedora-indestructible-test.qcow2'/>
      <target dev='vda' bus='virtio'/>
      <serial>fedora-disk</serial>
      <boot order='2'/>
    </disk>
    <disk type='file' device='cdrom'>
      <driver name='qemu' type='raw'/>
      <source file='/path/to/Fedora-Everything-netinst.iso'/>
      <target dev='sda' bus='sata'/>
      <boot order='1'/>
    </disk>
    <disk type='file' device='cdrom'>
      <driver name='qemu' type='raw'/>
      <source file='/tmp/desktop-ks.iso'/>
      <target dev='sdb' bus='sata'/>
    </disk>
    <interface type='network'>
      <source network='default'/>
      <model type='virtio'/>
    </interface>
    <graphics type='spice' autoport='yes' listen='127.0.0.1'/>
    <console type='pty'/>
  </devices>
</domain>
```

> **Important:** `<serial>fedora-disk</serial>` on the virtio disk is what
> makes udev expose `/dev/disk/by-id/virtio-fedora-disk` inside the guest,
> which is the path every `-example.ks` storage line points to. On
> Server use the Fedora Server DVD/netinst ISO as the first CDROM.

```bash
virsh define test.xml
virsh start indestructible-test
```

Boot from the install ISO, press `e` on the GRUB entry, append
`inst.ks=hd:LABEL=KS:/desktop-kickstart.ks` (or `server-kickstart.ks`) to
the `linux` line and boot with `Ctrl-X`. The default libvirt NAT network
gives the guest DHCP, which matches the examples.

For hibernation tests with the desktop examples, enable S4 in the domain
(`<suspend-to-disk enabled='yes'/>`) and use plain `virtio-vga` rather than
VirGL (`virtio-vga-gl`); the virtio GPU driver rejects S4 when VirGL is
enabled.

## Validate before use:

`ksvalidator <file>.ks`

- The `-example.ks`
files were tested end to end in VMs; the real templates share the same storage and `%pre-install` logic but still require replacing every `REPLACE_*` marker.

- Installer log: `/tmp/fedora-indestructible-pre-install.log`.
