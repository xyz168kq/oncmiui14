#!/usr/bin/env bash
# Survei ROM sebelum port HyperOS. Hanya mengunduh dan mengukur, tidak meng-upload apa pun.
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

# Bedah isi HyperOS
get "$PORT_URL" port.zip
unpack port.zip port
rm -f port/vendor.img
: > sizes
for p in system system_ext product mi_ext; do measure "port/$p.img" port >> sizes; done
note "HyperOS: ukuran partisi" < sizes
M="$W/mnt"
look(){ mount -o ro,loop "port/$1.img" "$M" || die "mount $1 gagal"; }
folders(){ du -xBM --apparent-size --max-depth="$1" "$M" | sed "s#$M#.#" | sort -rn | head -n "$2" | awk '{printf "%s %s; ",$1,$2}'; }
look product
folders 2 45 | note "product: per folder"
find "$M" -type d \( -path '*/app/*' -o -path '*/priv-app/*' \) -prune -exec du -sxB1M --apparent-size {} + | awk '{n=$2; sub(".*/","",n); if(index($2,"/pangu/")) n="pangu/" n; print $1, n}' | sort -rn > papps
awk '{printf "%s %s; ",$1,$2}' papps | head -c 3400 | note "product: semua app (bagian 1)"
awk '{printf "%s %s; ",$1,$2}' papps | tail -c +3401 | note "product: semua app (bagian 2)"
find "$M" -type f ! -path '*/app/*' ! -path '*/priv-app/*' -size +3M -printf '%s %P\n' | sort -rn | head -n 45 | awk '{printf "%dM %s; ",$1/1048576,$2}' | note "product: file besar di luar app"
app=$(awk '{s+=$1} END{print s+0}' papps); all=$(du -sxBM --apparent-size "$M" | cut -f1); umount "$M"
look system; folders 3 35 | note "system: per folder"; umount "$M"
look system_ext; folders 2 30 | note "system_ext: per folder"; umount "$M"
echo "product total ${all}, di antaranya app/priv-app ${app}M" | note "Ringkasan product"
