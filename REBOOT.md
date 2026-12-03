# Next reboots: shim + MOK for Limine

Run `./setup-shim-mok.sh` first. It must end with "6/6 Done" and print no `warning:` lines.
If verification fails, it stops before adding the boot entry. In that case, don't reboot into shim.

## Reboot 1: enroll the key (Secure Boot still OFF)

1. Reboot. Change nothing in the BIOS. The new "Limine (shim)" entry is first in BootOrder.
2. A blue **MokManager** screen ("Press any key to perform MOK management") appears.
   **It times out after about 10 seconds, so press a key straight away.**
3. Choose **Enroll MOK**, then **View key 0**. Check that the subject/fingerprint matches what the
   script printed. Press a key to go back, then choose **Continue**.
4. "Enroll the key(s)?" → **Yes**.
5. Type the **one-time password** you set during `mokutil --import`. No characters appear while you type.
6. Choose **Reboot**.
7. Limine should come up as normal and boot Omarchy.

If you miss the MokManager screen, run `mokutil --list-new` once you're logged in.
If it still lists the key, reboot and try again. If it doesn't, run
`sudo mokutil --import /var/lib/sbctl/keys/db/db.der` and reboot.

## Check while still in Omarchy (Secure Boot still off)

```
mokutil --test-key /var/lib/sbctl/keys/db/db.der   # "...is already enrolled"
efibootmgr | head -3                               # BootCurrent = the "Limine (shim)" entry
```

Don't continue until both checks pass.

## Reboot 2: turn Secure Boot ON

1. Reboot into the Razer BIOS → **Secure Boot: Enabled**. Leave the keys alone: System Mode stays "User"
   with the Microsoft keys. Make sure "Limine (shim)" is first in the boot order. Save and exit.
2. Limine should start and boot Omarchy. Its menu editor is now disabled; that's expected.
3. Check:
   ```
   mokutil --sb-state     # SecureBoot enabled
   bootctl status | grep 'Secure Boot'
   ```

## If something fails with Secure Boot on

- **Firmware "Security Violation" / shim won't start:** the firmware doesn't trust shim's Microsoft
  third-party CA. Turn Secure Boot off in the BIOS.
- **shim error loading grubx64.efi, or a Limine panic (hash/config mismatch):** turn Secure Boot off in the BIOS.

Either way, with Secure Boot off you can boot either entry: "Limine (shim)", or the untouched
"UEFI OS" (`\EFI\BOOT\BOOTX64.EFI`) fallback. Nothing was deleted.
With Secure Boot **on**, the "UEFI OS" fallback won't run. That's deliberate: it's unsigned and has no
enrolled config, so signing it would give a way around the hash checks.

## How it stays working after updates

- Kernel and snapshot changes: limine-entry-tool writes `#hash` entries into `limine.conf`. Then
  `90-limine-enroll-config` re-enrolls and re-signs Limine, and
  `/etc/boot/hooks/post.d/95-limine-shim-grubx64` copies the result to `grubx64.efi`.
- A `limine` package upgrade: `79-limine-sbat.hook` rebuilds the SBAT-stamped binary before
  `80-limine-efi-deploy.hook` installs it.
  Omarchy's own `99-omarchy-limine.hook` then copies plain upstream Limine over `limine_x64.efi`;
  `99-zz-limine-shim-resync.hook` runs after it to restore, re-enroll and re-sign the SBAT build.
  `95-limine-shim-grubx64` won't copy a binary without `.sbat` or a signature to `grubx64.efi`,
  so a broken build can't replace the working one.
- A `shim-signed` upgrade: `81-shim-limine-deploy.hook` copies the new shim and MokManager to the ESP.
- If you ever edit `/boot/limine.conf` by hand, run `sudo limine-enroll-config` afterwards.
  If you don't, the next boot panics with Secure Boot on.

## Undo

Restore `/etc/default/limine` from `/etc/default/limine.bak-pre-shim-*`, then run `sudo limine-update`.
To remove the extra entry, run `sudo efibootmgr -b XXXX -B`, using the "Limine (shim)" boot number.
