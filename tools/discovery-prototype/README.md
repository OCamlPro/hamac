# Hamac discovery and provisioning prototype

Local prototype for testing PXE-based zero-touch infrastructure provisioning using QEMU/KVM.

## Architecture

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                           Host Machine                                       │
│                                                                              │
│  ┌──────────────┐    ┌──────────────────┐    ┌──────────────┐              │
│  │   dnsmasq    │    │    Discovery     │    │    QEMU      │              │
│  │  DHCP/TFTP   │◄──►│     Server       │◄──►│     VMs      │              │
│  │  (port 67)   │    │   (port 8877)    │    │  (PXE boot)  │              │
│  └──────────────┘    │                  │    └──────────────┘              │
│         │            │  - /register     │           │                       │
│         │            │  - /provisioning │           │                       │
│         │            │  - /api/machines │           │                       │
│         │            │  - /images       │           │                       │
│         │            │                  │           │                       │
│         │            └──────────────────┘           │                       │
│         └───────────────────┴───────────────────────┘                       │
│                    virbr-hamac (10.99.0.0/24)                              │
└─────────────────────────────────────────────────────────────────────────────┘
```

## Provisioning flow

1. **PXE boot.** The machine powers on, gets DHCP and TFTP from dnsmasq, and
   boots the Alpine kernel with the hamac initramfs (`pxe-build/init`).
2. **Registration.** The initramfs collects hardware facts and sends them to
   `POST /register`. The discovery server keeps them as a hardware inventory,
   for expected machines only (allowed MAC or provisioning record).
3. **Provisioning record.** The initramfs fetches `GET /provisioning/<mac>`.
   The record is either pushed by `hamac provision-push`, or rendered by the
   discovery server for a machine described through `POST /api/machines`.
   Without a record the machine reboots and tries again at the next PXE boot:
   only machines an administrator described get installed (D66).
4. **Installation.** The OS image is written to disk (raw.zst + bmap, raw or
   qcow2), or, for `netinstall`, d-i is started with the preseed from
   `GET /provisioning/<mac>/preseed`.
5. **First boot.** The cloud-init from `GET /provisioning/<mac>/cloud-init`
   is injected as a NoCloud seed and runs on first boot.

## Components

1. **dnsmasq**: DHCP and TFTP for PXE boot.
2. **hamac-discovery**: provisioning records, allowed MACs, machines,
   hardware inventory and OS images. See `pkgs/hamac-discovery`.
3. **QEMU VMs**: test machines that boot over PXE.

## Quick start

```bash
sudo ./setup-network.sh        # isolated bridge virbr-hamac
sudo ./start-dnsmasq.sh        # DHCP + TFTP
./start-discovery-server.sh    # provisioning plane 10.99.0.1:8877, admin plane https://localhost:8878

# The admin plane requires a client certificate of the lab CA, created by
# start-discovery-server.sh in ~/.local/state/hamac-lab/pki.
PKI=~/.local/state/hamac-lab/pki
ADMIN="--cacert $PKI/ca/ca.crt --cert $PKI/operator.crt --key $PKI/operator.key"

# Describe the machine (or use `hamac provision-push`), then boot it.
curl $ADMIN -X POST https://localhost:8878/api/machines \
  -H 'Content-Type: application/json' \
  -d '{"mac": "52:54:00:12:34:56", "profile_name": "dev_workstation",
       "params": {"username": "dev"}}'
./spawn-vm.sh node1

curl $ADMIN https://localhost:8878/nodes    # hardware inventory
```

## Kernel Command Line Options

The initramfs accepts these kernel parameters:

| Parameter | Description | Default |
|-----------|-------------|---------|
| `hamac.discovery=URL` | Discovery server URL | `http://10.0.2.2:8877` |
| `hamac.hostname=NAME` | Node hostname | `hamac-node-$$` |
| `hamac.disk=DEVICE` | Target disk device | auto-detect |

## Files

- `setup-network.sh` - Create isolated network bridge
- `teardown-network.sh` - Remove network bridge
- `start-dnsmasq.sh` - Start DHCP/TFTP server
- `stop-dnsmasq.sh` - Stop DHCP/TFTP server
- `dnsmasq.conf` - dnsmasq configuration
- `start-discovery-server.sh` - Start OCaml discovery server
- `spawn-vm.sh` - Create a test VM with PXE boot
- `pxe-build/init` - Initramfs init script (registration + provisioning)
- `e2e-hamac-test.sh` - End-to-end test: push a record, PXE-boot a VM
- `tftp/` - PXE boot files (kernel, initramfs)
- `images/` - OS images for provisioning

## Network Configuration

- Bridge: `virbr-hamac`
- Subnet: `10.99.0.0/24`
- Gateway/Discovery: `10.99.0.1`
- DHCP range: `10.99.0.100-10.99.0.200`
- Discovery server: provisioning plane `10.99.0.1:8877`, admin plane `https://localhost:8878` (mTLS)

## Requirements

- QEMU/KVM
- dnsmasq
- bridge-utils (for brctl)
- OCaml with cohttp-lwt-unix (already among Hamac dependencies)

## Security Notes

- **ANSSI Recommendation**: Using pre-built, signed OS images is more secure than network installation
- Images should be built in a secure CI/CD pipeline
- Production deployments should verify image signatures
- The NoCloud datasource is injected locally, no network metadata service needed
