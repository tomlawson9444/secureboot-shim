#!/usr/bin/env bash
# Shim + MOK Secure Boot chain for Limine on Omarchy.
#
#   firmware (Microsoft db) -> shimx64.efi (MS-signed)
#     -> grubx64.efi = Limine, SBAT-stamped, config-hash-enrolled, signed with sbctl db key (enrolled as MOK)
#       -> limine.conf (verified against enrolled BLAKE2B)
#         -> kernel + initramfs (verified against #hash in limine.conf)
#
# Run as your normal user (yay refuses root). It calls sudo itself.
# Idempotent: safe to re-run. Deletes nothing; the existing "UEFI OS" boot entry stays.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ESP=/boot
LDIR="$ESP/EFI/limine"
LABEL="Limine (shim)"
SHIM_LOADER='\EFI\limine\shimx64.efi'

step() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
ok()   { printf '\033[32m  ok:\033[0m %s\n' "$*"; }
warn() { printf '\033[33m  warning:\033[0m %s\n' "$*"; }
die()  { printf '\033[31m  error:\033[0m %s\n' "$*" >&2; exit 1; }

((EUID != 0)) || die "Run as your normal user, not root."
sudo -v

# ---------------------------------------------------------------------------
step "1/6  Install shim-signed (AUR) and mokutil"
yay -S --needed shim-signed
sudo pacman -S --needed mokutil binutils
SHIM_SRC=$(pacman -Qlq shim-signed | grep -E '/shimx64\.efi$' | head -n1 || true)
MM_SRC=$(pacman -Qlq shim-signed | grep -E '/mmx64\.efi$' | head -n1 || true)
[[ -f "$SHIM_SRC" && -f "$MM_SRC" ]] || die "shimx64.efi / mmx64.efi not found in shim-signed package."
ok "shim: $SHIM_SRC"
ok "MokManager: $MM_SRC"

# ---------------------------------------------------------------------------
step "2/6  sbctl keys -> MOK enrollment request"
if ! sudo sbctl setup --print-state --json 2>/dev/null | grep -q '"installed": *true'; then
	echo "  No sbctl keys exist yet; creating them (files only, firmware untouched)."
	sudo sbctl create-keys
fi
KEYDIR=""
for d in /var/lib/sbctl/keys /usr/share/secureboot/keys; do
	if sudo test -f "$d/db/db.pem"; then KEYDIR=$d; break; fi
done
[[ -n "$KEYDIR" ]] || die "Could not find sbctl db.pem."
DER="$KEYDIR/db/db.der"
sudo openssl x509 -in "$KEYDIR/db/db.pem" -outform DER -out "$DER"
ok "Exported $DER"
sudo openssl x509 -in "$KEYDIR/db/db.pem" -noout -subject -fingerprint -sha256 | sed 's/^/  /'

if sudo mokutil --test-key "$DER" 2>&1 | grep -qi 'already enrolled'; then
	ok "Key is already enrolled in MOK; skipping import."
else
	echo "  mokutil will now ask for a one-time password. You will type it again in MokManager on reboot."
	sudo mokutil --import "$DER"
	sudo mokutil --list-new >/dev/null && ok "Enrollment request queued (mokutil --list-new shows it)."
fi

# ---------------------------------------------------------------------------
step "3/6  Install helpers + hooks, SBAT-stamp Limine, deploy shim next to Limine"
sudo install -Dm755 "$HERE/files/limine-sbat-build"      /usr/local/bin/limine-sbat-build
sudo install -Dm755 "$HERE/files/shim-limine-deploy"     /usr/local/bin/shim-limine-deploy
sudo install -Dm755 "$HERE/files/95-limine-shim-grubx64" /etc/boot/hooks/post.d/95-limine-shim-grubx64
sudo install -Dm644 "$HERE/files/79-limine-sbat.hook"        /etc/pacman.d/hooks/79-limine-sbat.hook
sudo install -Dm644 "$HERE/files/81-shim-limine-deploy.hook" /etc/pacman.d/hooks/81-shim-limine-deploy.hook
sudo install -Dm644 "$HERE/files/99-zz-limine-shim-resync.hook" /etc/pacman.d/hooks/99-zz-limine-shim-resync.hook
ok "Helpers and hooks installed"

sudo /usr/local/bin/limine-sbat-build

# Pre-existing enroll hooks must be there, otherwise snapshot/kernel updates break the enrolled hash.
for h in /etc/boot/hooks/pre.d/10-limine-reset-enroll /etc/boot/hooks/post.d/90-limine-enroll-config; do
	[[ -e "$h" ]] || die "Missing $h (needed with config enrollment)."
done

# ---------------------------------------------------------------------------
step "4/6  Limine settings: no UKIs, hashes on, config enrollment on, SBAT binary as source"
CONF=/etc/default/limine
BACKUP="$CONF.bak-pre-shim-$(date +%Y%m%d-%H%M%S)"
sudo cp -a "$CONF" "$BACKUP"
ok "Backed up $CONF -> $BACKUP"
setkv() { # key value  (replace existing line or append)
	if sudo grep -qE "^[[:space:]]*$1[[:space:]]*=" "$CONF"; then
		sudo sed -i -E "s|^[[:space:]]*$1[[:space:]]*=.*|$1=$2|" "$CONF"
	else
		printf '%s=%s\n' "$1" "$2" | sudo tee -a "$CONF" >/dev/null
	fi
}
if ! sudo grep -q 'shim + MOK chain' "$CONF"; then
	printf '\n# --- shim + MOK chain (see %s) ---\n' "$HERE" | sudo tee -a "$CONF" >/dev/null
fi
setkv ENABLE_UKI no                       # overrides /etc/limine-entry-tool.d/omarchy-uki.conf
setkv ENABLE_VERIFICATION yes
setkv ENABLE_ENROLL_LIMINE_CONFIG yes
setkv LIMINE_BINARY_PATH '"/usr/local/share/limine-sbat/BOOTX64.EFI"'
sudo grep -E '^(ENABLE_UKI|ENABLE_VERIFICATION|ENABLE_ENROLL_LIMINE_CONFIG|LIMINE_BINARY_PATH)=' "$CONF" | sed 's/^/  /'

sudo /usr/local/bin/shim-limine-deploy

echo "  Rebuilding Limine binary + entries (limine-update, no new EFI entry is registered by it)..."
sudo limine-update
sudo limine-snapper-sync || warn "limine-snapper-sync reported a problem (snapshot entries only)."
# Belt and braces: enroll + sign + copy once more against the final limine.conf.
sudo limine-enroll-config
sudo /etc/boot/hooks/post.d/95-limine-shim-grubx64

# ---------------------------------------------------------------------------
step "Verify the chain"
fail=0
for f in "$LDIR/shimx64.efi" "$LDIR/mmx64.efi" "$LDIR/limine_x64.efi" "$LDIR/grubx64.efi" "$ESP/limine.conf"; do
	sudo test -f "$f" && ok "present: $f" || { warn "missing: $f"; fail=1; }
done
sudo cmp -s "$LDIR/limine_x64.efi" "$LDIR/grubx64.efi" && ok "grubx64.efi == limine_x64.efi" || { warn "grubx64.efi differs from limine_x64.efi"; fail=1; }
sudo objdump -h "$LDIR/grubx64.efi" | grep -q ' \.sbat ' && ok "grubx64.efi has .sbat section" || { warn "no .sbat in grubx64.efi"; fail=1; }

sec=$(sudo objdump -p "$LDIR/grubx64.efi" | awk '/Security Directory/{print $4; exit}')
[[ -n "$sec" && $((16#$sec)) -gt 0 ]] && ok "grubx64.efi carries an Authenticode signature" || { warn "grubx64.efi is NOT signed"; fail=1; }
sudo sbctl verify 2>/dev/null | grep -E 'limine|grubx64' | sed 's/^/  sbctl: /' || true

cfg_hash=$(sudo b2sum "$ESP/limine.conf" | awk '{print $1}')
sudo grep -a -q "$cfg_hash" "$LDIR/grubx64.efi" && ok "limine.conf hash is enrolled in grubx64.efi" || { warn "enrolled hash != current limine.conf"; fail=1; }

unhashed=$(sudo grep -nE '^[[:space:]]*(kernel_path|module_path|dtb_path)[[:space:]]*:' "$ESP/limine.conf" | grep -v '#' || true)
if [[ -n "$unhashed" ]]; then warn "paths without #hash (Limine will panic under SB):"; echo "$unhashed" | sed 's/^/    /'; fail=1
else ok "every kernel_path/module_path has a #hash"; fi
nk=$(sudo grep -cE '^[[:space:]]*kernel_path[[:space:]]*:.*#[0-9a-f]{128}' "$ESP/limine.conf" || true)
ok "$nk hashed kernel entries"
ukis=$(sudo grep -nE '^[[:space:]]*(image_path|path)[[:space:]]*:.*EFI/Linux/' "$ESP/limine.conf" || true)
[[ -z "$ukis" ]] && ok "no UKI chainload entries left" || { warn "UKI entries remain (will fail under SB):"; echo "$ukis" | sed 's/^/    /'; }

((fail == 0)) || die "Verification failed; NOT adding the boot entry. Nothing in firmware was changed except the MOK request."

# ---------------------------------------------------------------------------
step "5/6  Add a NEW firmware boot entry for shim (existing entries untouched)"
SRC=$(findmnt -no SOURCE "$ESP")
DISK="/dev/$(lsblk -no PKNAME "$SRC")"
PART=$(cat "/sys/class/block/$(basename "$SRC")/partition")
if sudo efibootmgr | grep -Fqi 'shimx64.efi'; then
	ok "A shim boot entry already exists; not adding another."
else
	sudo efibootmgr --create --disk "$DISK" --part "$PART" --loader "$SHIM_LOADER" --label "$LABEL" >/dev/null
	ok "Created '$LABEL' -> $DISK part $PART $SHIM_LOADER (placed first in BootOrder)"
fi
sudo efibootmgr | grep -E '^(BootOrder|Boot[0-9A-F]{4})' | sed 's/^/  /'

step "6/6  Done. See REBOOT.md for exactly what to do next."
