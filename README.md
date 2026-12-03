# secureboot-shim

Secure Boot for Omarchy's Limine bootloader through **shim + MOK**. Your firmware keeps its factory
Microsoft keys and System Mode stays "User"; no Setup Mode or custom PK/KEK is needed.

```
firmware (Microsoft db) -> shimx64.efi (MS-signed, from shim-signed)
  -> grubx64.efi = Limine, SBAT-stamped, config-hash-enrolled, signed with the sbctl db key (enrolled as a MOK)
    -> limine.conf (verified against the enrolled BLAKE2B hash)
      -> kernel + initramfs (verified against the #hash entries in limine.conf)
```

## Usage

```
./setup-shim-mok.sh      # run as your normal user; it uses sudo where it needs to
```

Then follow [REBOOT.md](REBOOT.md) for the two reboots: MOK enrollment, then turning Secure Boot on.

You can run the script again safely. It deletes nothing, backs up `/etc/default/limine`, and adds a
new "Limine (shim)" firmware entry while leaving the existing one alone.

## What gets installed

| File | Installed to | Purpose |
|---|---|---|
| `files/limine-sbat-build` | `/usr/local/bin/` | Adds a `.sbat` section to Limine's EFI binary, which shim ≥ 15.3 requires |
| `files/shim-limine-deploy` | `/usr/local/bin/` | Copies shim and MokManager next to Limine on the ESP |
| `files/95-limine-shim-grubx64` | `/etc/boot/hooks/post.d/` | Keeps `grubx64.efi` in sync with the enrolled, signed Limine; never copies a binary without `.sbat` or a signature |
| `files/79-limine-sbat.hook` | `/etc/pacman.d/hooks/` | Rebuilds the SBAT binary when the `limine` package is upgraded |
| `files/81-shim-limine-deploy.hook` | `/etc/pacman.d/hooks/` | Redeploys shim when the `shim-signed` package is upgraded |
| `files/99-zz-limine-shim-resync.hook` | `/etc/pacman.d/hooks/` | Runs after Omarchy's `99-omarchy-limine.hook` (which deploys plain upstream Limine) and re-enrolls the SBAT build |

## Requirements

Omarchy (Arch) with Limine and `limine-entry-tool` / `limine-snapper-sync`, plus `sbctl`, `yay`
(for `shim-signed` from the AUR), `mokutil` and `binutils`. UKIs get turned off, because Limine
chainloading unsigned UKIs fails once Secure Boot is on.
