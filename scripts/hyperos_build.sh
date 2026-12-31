#!/usr/bin/env bash
# Port HyperOS Global (spes) ke onclite di atas basis CraftRom A13.
set -uo pipefail
W=${W:-$PWD/work}; mkdir -p "$W/mnt"; cd "$W"
note(){ local t="$1" m; m=$(head -c 3500); m=${m//'%'/%25}; m=${m//$'\r'/}; m=${m//$'\n'/%0A}; echo "::notice title=$t::$m"; }
die(){ echo "::error title=Survei gagal::$*"; exit 1; }
get(){ [ -s "$2" ] || aria2c -q -x8 -s8 --file-allocation=none -o "$2" "$1" || die "unduhan $2 gagal"; unzip -l "$2" >/dev/null || die "$2 bukan ZIP valid"; }
cat > sdat2img.py <<'PY'
import sys
tl,dat,out=sys.argv[1:]
L=open(tl).read().split('\n'); cmds=[]
for l in L[4 if int(L[0])>=2 else 2:]:
    if not l: continue
    c,r=l.split(' ',1); n=[int(x) for x in r.split(',')]
    cmds.append((c,list(zip(n[1::2],n[2::2]))))
with open(dat,'rb') as f, open(out,'wb') as o:
    for c,rs in cmds:
        if c!='new': continue
        for b,e in rs:
            o.seek(b*4096); left=(e-b)*4096
            while left:
                d=f.read(min(left,1<<20)); assert d, 'new.dat terpotong'
                o.write(d); left-=len(d)
    o.truncate(max(e for _,rs in cmds for _,e in rs)*4096)
PY
kernel_ver(){ python3 - "$1" <<'PY'
import sys,zlib,re
d=open(sys.argv[1],'rb').read(); blobs=[d]; i=d.find(b'\x1f\x8b\x08')
if i>=0:
    try: blobs.append(zlib.decompressobj(31).decompress(d[i:]))
    except Exception: pass
for b in blobs:
    m=re.search(rb'Linux version (\d[^ ]*)',b)
    if m: print(m[1].decode()); break
else: print('tidak terbaca')
PY
}
unpack(){ # zip direktori
  mkdir -p "$2"
  if unzip -l "$1" | grep -q ' payload.bin$'; then
    unzip -q -o "$1" payload.bin -d "$2" && rm -f "$1"
    "$W/pd/payload-dumper-go" -o "$2/img" "$2/payload.bin" >/dev/null || die "payload.bin gagal dibongkar"
    mv "$2"/img/*.img "$2"/ && rm -f "$2/payload.bin"
  else
    unzip -q -o "$1" -d "$2" && rm -f "$1"
    local n p
    for n in "$2"/*.new.dat.br; do [ -e "$n" ] && brotli -d --rm "$n"; done
    for n in "$2"/*.new.dat; do
      [ -e "$n" ] || continue; p=${n%.new.dat}
      python3 "$W/sdat2img.py" "$p.transfer.list" "$n" "$p.img" || die "gagal konversi $n"; rm -f "$n"
    done
  fi
}
measure(){ # img label -> satu baris
  local img=$1 sz used=gagal-mount
  [ -f "$img" ] || return 0
  if [ "$(head -c4 "$img" | od -An -tx1 | tr -d ' ')" = 3aff26ed ]; then simg2img "$img" "$img.raw" && mv "$img.raw" "$img"; fi
  sz=$(( $(stat -c%s "$img") / 1048576 ))
  if mount -o ro,loop "$img" "$W/mnt" 2>/dev/null; then
    used=$(du -sxBM --apparent-size "$W/mnt" | cut -f1)
    find "$W/mnt" -maxdepth 4 -name build.prop -exec grep -hE '^ro\.(build\.version\.(release|sdk|incremental)|vndk\.version|board\.platform|product\.first_api_level|product\.(system|vendor|product)\.device|treble\.enabled|apex\.updatable)=' {} + >> "$W/$2.props" 2>/dev/null
    if [ "$2" = port ]; then find "$W/mnt" -mindepth 2 -maxdepth 4 -type d \( -path '*/app/*' -o -path '*/priv-app/*' \) -prune -exec du -sxBM --apparent-size {} + | sed "s#$W/mnt#$(basename "$img" .img)#" >> "$W/apps"; fi
    umount "$W/mnt"
  fi
  echo "$(basename "$img" .img): image ${sz} MiB, isi ${used}, $(blkid -o value -s TYPE "$img" 2>/dev/null)"
}
mkdir -p pd
[ -x pd/payload-dumper-go ] || { curl -sSfL https://github.com/ssut/payload-dumper-go/releases/download/1.2.2/payload-dumper-go_1.2.2_linux_amd64.tar.gz | tar -xz -C pd || die "payload-dumper-go gagal diunduh"; }
modprobe erofs 2>/dev/null || true

SYS_MB=${SYS_MB:-3584}
command -v rsync >/dev/null || die "rsync tidak ada"
get "$BASE_URL" base.zip; cp base.zip template.zip; unpack base.zip base
get "$PORT_URL" port.zip; unpack port.zip port
for i in port/system.img port/system_ext.img port/product.img port/mi_ext.img base/system.img base/vendor.img; do
  [ -f "$i" ] || continue
  if [ "$(head -c4 "$i" | od -An -tx1 | tr -d ' ')" = 3aff26ed ]; then simg2img "$i" "$i.raw" && mv "$i.raw" "$i"; fi
done
for i in port/system.img port/system_ext.img port/product.img base/system.img base/vendor.img; do [ -f "$i" ] || die "$i tidak ada"; done
N=$W/new; R=$W/src; mkdir -p "$N" "$R"
ro(){ mount -o ro,loop "$1" "$R" || die "mount $1 gagal"; }
files=0
for i in port/system.img port/system_ext.img port/product.img port/mi_ext.img; do [ -f "$i" ] || continue; ro "$i"; files=$((files+$(find "$R" | wc -l))); umount "$R"; done
truncate -s 6500M system.img
mke2fs -q -F -t ext4 -b 4096 -m 0 -O ^has_journal -N $(((files+4000)*2)) -L system -M / system.img || die "mke2fs gagal"
mount -o loop system.img "$N" || die "mount image baru gagal"
copy(){ # sumber tujuan [exclude...]
  local img=$1 dst=$2; shift 2; ro "$img"; mkdir -p "$dst"
  rsync -aHAXS --numeric-ids --exclude=/lost+found "$@" "$R/" "$dst/" || die "menyalin $img gagal (kemungkinan tidak muat): $(df -BM --output=used,avail "$N" | tail -1)"
  umount "$R"
}
APPS="Velvet ExtraPhotoGlobal MiuiCamera MIUIMusicGlobal MIUIAICR MIUICleanMasterGlobal-cleaner Backup AndroidSystemIntelligence_Infrastructure MiuiBugReportGlobal MIUICloudBackupGlobal cit YouTube Gmail2 MIUIVideoPlayer Maps SpeechServicesByGoogle MiuiBiometric Chrome64 MIUIMiPicks MiLinkGlobal GoogleOne GameCenterGlobal talkback CalendarGoogle CameraTools_beta PaymentService_Global MIUIYellowPageGlobal MSA-Global Messages GoogleContacts Wellbeing PrivateComputeServices PersonalSafety MIUIAod MIUIGlobalMinusScreenWidget MIUISystemAppUpdater Updater GoogleRestore"
ex=(--exclude=/data-app --exclude=/pangu --exclude=/media/wallpaper/wallpaper_group --exclude=/usr/srec --exclude=/etc/precust_theme "--exclude=/app/*/oat" "--exclude=/priv-app/*/oat")
for a in $APPS; do ex+=("--exclude=/app/$a" "--exclude=/priv-app/$a"); done
ro port/product.img; miss=; for a in $APPS; do [ -e "$R/app/$a" ] || [ -e "$R/priv-app/$a" ] || miss="$miss $a"; done; umount "$R"

copy port/system.img "$N" "--exclude=/system/app/*/oat" "--exclude=/system/priv-app/*/oat"
copy port/system_ext.img "$N/system_ext" "--exclude=/app/*/oat" "--exclude=/priv-app/*/oat"
# VNDK: vendor CraftRom memakai v33
vndk33(){ ls -d "$N"/system/apex/*vndk.current* "$N"/system/apex/*vndk.v33* "$N"/system_ext/apex/*vndk.current* "$N"/system_ext/apex/*vndk.v33* 2>/dev/null | head -1; }
if [ -n "$(vndk33)" ]; then v="sudah ada: $(basename "$(vndk33)")"; else
  ro base/system.img
  f=$(ls -d "$R"/system/apex/*vndk.current* "$R"/system/apex/*vndk.v33* "$R"/system/system_ext/apex/*vndk.v33* "$R"/system_ext/apex/*vndk.v33* 2>/dev/null | head -1)
  [ -n "$f" ] || die "APEX VNDK 33 tidak ketemu di HyperOS maupun basis"
  mkdir -p "$N/system_ext/apex"; rsync -aHAX "$f" "$N/system_ext/apex/" || die "salin VNDK gagal"
  v="disalin dari basis: $(basename "$f")"; umount "$R"
fi
rm -rf "$N"/system_ext/apex/com.android.vndk.v30*
copy port/product.img "$N/product" "${ex[@]}"
if [ -f port/mi_ext.img ]; then copy port/mi_ext.img "$N/mi_ext"; fi

lbl(){ setfattr -h -n security.selinux -v "u:object_r:$1:s0" "$2"; }
# layanan kosong yang dicari MIUI/HyperOS
rc=$N/system/etc/init/onclite_dummy.rc
for n in closepocket disablefreqhop enablefreqhop; do printf 'service %s /system/bin/sh -c "exit 0"\n    user shell\n    group shell\n    seclabel u:r:shell:s0\n    oneshot\n    disabled\n\n' "$n"; done > "$rc"
chmod 644 "$rc"; lbl system_file "$rc"
# BUILD DEBUG: ADB tanpa otorisasi, supaya log bisa diambil saat layar belum hidup
bp=$N/system/build.prop
{ grep -vE '^(ro\.adb\.secure|persist\.sys\.usb\.config)=' "$bp"; printf '\nro.adb.secure=0\npersist.sys.usb.config=mtp,adb\n'; } > bp.tmp && cat bp.tmp > "$bp"
m=$N/system/etc/vintf/compatibility_matrix.device.xml
if [ -f "$m" ]; then sed 's/optional="false"/optional="true"/g' "$m" > m.tmp && cat m.tmp > "$m"; fi
# pelajaran MIUI 14
les=
printf 'persist.sys.disable_rescue=true\n' >> "$bp"
cil=$N/system/etc/selinux/plat_sepolicy.cil
has_type(){ grep -q "^(type $1)" "$cil"; }
if has_type vendor_default_prop; then echo '(allow system_server vendor_default_prop (property_service (set)))' >> "$cil"; les="$les quick_charge"; fi
if has_type sysfs_leds && has_type system_app; then
  printf '%s\n' '(allow system_app sysfs_leds (dir (search read open getattr)))' '(allow system_app sysfs_leds (file (read write open getattr)))' '(allow system_app sysfs_leds (lnk_file (read getattr)))' >> "$cil"
  t=$N/system/etc/init/onclite_torch.rc
  { echo 'on property:sys.boot_completed=1'; for d in flashlight led:torch_0 led:torch_1 led:switch_0; do printf '    chown system system /sys/class/leds/%s/brightness\n    chmod 0664 /sys/class/leds/%s/brightness\n' $d $d; done; } > "$t"
  chmod 644 "$t"; lbl system_file "$t"; les="$les senter"
fi
for f in $(grep -rlE '^[[:space:]]*(service|start) mqsasd' "$N"/*.rc "$N"/system/etc/init "$N"/system_ext/etc/init 2>/dev/null); do
  sed -E 's/^([[:space:]]*)start mqsasd([[:space:]]|$)/\1# start mqsasd\2/; /^service mqsasd /a\    disabled' "$f" > rc.tmp && cat rc.tmp > "$f"; les="$les mqsasd($(basename "$f"))"
done
# label SELinux wajib lengkap
unl=$(python3 - "$N" <<'PY'
import os,sys
n=0; root=sys.argv[1]
def chk(p):
    global n
    try: os.getxattr(p,'security.selinux',follow_symlinks=False)
    except OSError:
        n+=1
        if n<=15: sys.stderr.write('tanpa label: '+p[len(root):]+'\n')
        t=b'rootfs' if p==root else b'system_file'
        os.setxattr(p,'security.selinux',b'u:object_r:'+t+b':s0\0',follow_symlinks=False)
chk(root)
for d,ds,fs in os.walk(root):
    for x in ds+fs: chk(os.path.join(d,x))
print(n)
PY
)
[ "$unl" -le 40 ] || die "terlalu banyak file tanpa label SELinux ($unl), xattr tidak ikut tersalin"
used=$(df -BM --output=used "$N" | tail -1 | tr -dc 0-9)
{ echo "Terpakai ${used} MiB, batas sekitar $((SYS_MB-60)) MiB"; du -xBM --max-depth=2 "$N" | sed "s#$N#.#" | sort -rn | head -n 30 | awk '{printf "%s %s; ",$1,$2}'; } | note "Ukuran hasil rakit"
{ find "$N"/product/app "$N"/product/priv-app "$N"/system_ext/priv-app "$N"/system_ext/apex "$N"/system/system/apex -mindepth 1 -maxdepth 1 -exec du -sxBM {} + | sed "s#$N/##" | sort -rn | head -n 60 | awk '{printf "%s %s; ",$1,$2}'; } | note "App dan APEX yang tersisa"
umount "$N"
e2fsck -fy system.img >/dev/null 2>&1; [ $? -le 1 ] || die "image system rusak"
resize2fs system.img ${SYS_MB}M >/dev/null 2>&1 || die "masih kelebihan: terpakai ${used} MiB untuk partisi ${SYS_MB} MiB"
e2fsck -fn system.img >/dev/null 2>&1 || die "image system rusak setelah dikecilkan"
[ "$(stat -c%s system.img)" = $((SYS_MB*1048576)) ] || die "ukuran image salah"
free="$(( $(dumpe2fs -h system.img 2>/dev/null | awk -F: '/^Free blocks/{print $2+0}') / 256 ))M"

# vendor: nama file audio yang dicari pustaka MIUI
e2fsck -fy -E unshare_blocks base/vendor.img >/dev/null 2>&1
mount -o loop base/vendor.img "$R" || die "mount vendor gagal"
au=tidak-ketemu; a=$R/etc/audio_policy_configuration.xml
[ -f "$a" ] || a=$R/etc/audio/audio_policy_configuration.xml
if [ -f "$a" ]; then au=ditambahkan; for s in cn global; do t=${a%.xml}_$s.xml; [ -f "$t" ] || { cp "$a" "$t" && chmod 644 "$t" && lbl vendor_configs_file "$t"; }; done; fi
e=$R/etc; vl=
if [ ! -f "$e/media_profiles_vendor.xml" ] && [ -f "$e/media_profiles_V1_0.xml" ]; then
  cp "$e/media_profiles_V1_0.xml" "$e/media_profiles_vendor.xml"; chown 0:0 "$e/media_profiles_vendor.xml"; chmod 644 "$e/media_profiles_vendor.xml"
  lbl vendor_configs_file "$e/media_profiles_vendor.xml"; vl="$vl media_profiles"
fi
# display.config diturunkan ke 1.9 hanya kalau vendor memang tidak punya pustaka 2.0
if ls "$R"/lib64/vendor.display.config@2.0* "$R"/lib/vendor.display.config@2.0* >/dev/null 2>&1; then vl="$vl display.config=2.0-ada-pustakanya(dibiarkan)"
elif ls "$R"/lib64/vendor.display.config@1.9* >/dev/null 2>&1 && [ -f "$e/vintf/manifest.xml" ]; then
  python3 - "$e/vintf/manifest.xml" > vm.tmp <<'PY'
import sys,re
s=open(sys.argv[1]).read()
def fix(m):
    b=m[0]
    if '<name>vendor.display.config</name>' in b: b=b.replace('<version>2.0</version>','<version>1.9</version>').replace('@2.0::','@1.9::')
    return b
sys.stdout.write(re.sub(r'<hal\b.*?</hal>',fix,s,flags=re.S))
PY
  if ! cmp -s vm.tmp "$e/vintf/manifest.xml"; then cat vm.tmp > "$e/vintf/manifest.xml"; vl="$vl display.config->1.9"; fi
fi
umount "$R"
printf 'Sisa ruang system: %s\nVNDK: %s\nLabel yang diperbaiki: %s\nAudio vendor: %s\nDi daftar buang tapi tidak ada:%s\n' "$free" "$v" "$unl" "$au" "${miss:- -}" | note "Hasil rakit"

printf 'System:%s\nVendor:%s\n' "${les:- -}" "${vl:- -}" | note "Pelajaran MIUI 14 yang diterapkan"
cat > img2sdat.py <<'PY'
import sys
img,name=sys.argv[1:]
B=4096; Z=bytes(B); new=[]; zero=[]; n=0
def add(l,i):
    if l and l[-1][1]==i and i-l[-1][0]<1024: l[-1][1]=i+1
    else: l.append([i,i+1])
with open(img,'rb') as f, open(name+'.new.dat','wb') as o:
    while True:
        b=f.read(B)
        if not b: break
        if b==Z: add(zero,n)
        else: add(new,n); o.write(b)
        n+=1
cmd=[f'{c} 2,{s},{e}' for c,l in (('new',new),('zero',zero)) for s,e in l]
open(name+'.transfer.list','w').write('\n'.join(['4',str(n),'0','0',f'erase 2,0,{n}']+cmd)+'\n')
PY
rm -rf port base/system.img z out; mkdir z out
for p in system vendor; do
  img=system.img; [ $p = vendor ] && img=base/vendor.img
  python3 img2sdat.py "$img" z/$p || die "img2sdat $p gagal"; rm -f "$img"
  brotli -q 5 --rm -f z/$p.new.dat || die "brotli $p gagal"; : > z/$p.patch.dat
done
Z=out/HyperOS1-onclite-debug-unofficial.zip
mv template.zip "$Z"; (cd z && zip -q -0 "../$Z" *) || die "mengemas ZIP gagal"
unzip -tq "$Z" >/dev/null || die "ZIP akhir rusak"
ls -l "$Z" | awk '{printf "ZIP: %d MiB\n",$5/1048576}' | note "ZIP siap"
