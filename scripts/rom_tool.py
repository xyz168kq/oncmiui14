#!/usr/bin/env python3
"""Local Android OTA archive extraction and repacking helpers."""

from __future__ import annotations

import argparse
import fnmatch
import json
import os
import shutil
import stat
import subprocess
import sys
import zipfile
from pathlib import Path, PurePosixPath
from typing import Iterable


ROOT = Path(__file__).resolve().parents[1]
WORK = ROOT / "work"
OUT = WORK / "out"
TOOLS = ROOT / "tools"
OUTPUT = ROOT / "output"


def run(command: list[str], *, cwd: Path | None = None) -> None:
    print("+", " ".join(str(part) for part in command), flush=True)
    subprocess.run(command, cwd=cwd, check=True)


def require_program(name: str) -> str:
    path = shutil.which(name)
    if not path:
        raise RuntimeError(f"Required program not found in PATH: {name}")
    return path


def find_tool(name: str, candidates: Iterable[Path], suffix: str | None = None) -> Path:
    for candidate in candidates:
        if candidate.is_file() and (suffix is None or candidate.name.endswith(suffix)):
            return candidate
    for path in TOOLS.rglob(name):
        if path.is_file() and (suffix is None or path.name.endswith(suffix)):
            return path
    raise RuntimeError(f"Could not find {name} under {TOOLS}; run scripts/setup_tools.sh")


def archive_arg(parser: argparse.ArgumentParser, label: str) -> None:
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument(f"--{label}-zip", help=f"local {label} recovery ZIP")
    group.add_argument(f"--{label}-url", help=f"URL of the {label} recovery ZIP")


def stage_archive(label: str, local_path: str | None, url: str | None) -> Path:
    destination = WORK / label / f"{label}.zip"
    destination.parent.mkdir(parents=True, exist_ok=True)
    if url:
        run(
            [
                require_program("aria2c"),
                "-x",
                "16",
                "-s",
                "16",
                "-d",
                str(destination.parent),
                "-o",
                destination.name,
                url,
            ]
        )
    else:
        source = Path(local_path or "").expanduser().resolve()
        if not source.is_file():
            raise RuntimeError(f"Input archive does not exist: {source}")
        if source != destination.resolve():
            shutil.copy2(source, destination)
    if not zipfile.is_zipfile(destination):
        raise RuntimeError(f"Input is not a valid ZIP archive: {destination}")
    return destination


def members_by_basename(archive: zipfile.ZipFile, basename: str) -> list[str]:
    return [
        name
        for name in archive.namelist()
        if not name.endswith("/") and PurePosixPath(name).name == basename
    ]


def extract_member(archive: zipfile.ZipFile, member: str, destination: Path) -> Path:
    destination.parent.mkdir(parents=True, exist_ok=True)
    with archive.open(member) as source, destination.open("wb") as target:
        shutil.copyfileobj(source, target)
    info = archive.getinfo(member)
    mode = (info.external_attr >> 16) & 0xFFFF
    if mode:
        destination.chmod(stat.S_IMODE(mode))
    return destination


def extract_named(archive: zipfile.ZipFile, basename: str, destination: Path) -> Path:
    matches = members_by_basename(archive, basename)
    if not matches:
        raise RuntimeError(f"Archive is missing {basename}")
    return extract_member(archive, matches[0], destination)


def extract_meta_inf(archive: zipfile.ZipFile, destination: Path) -> None:
    names = [name for name in archive.namelist() if name.startswith("META-INF/")]
    if not names:
        raise RuntimeError("Base archive is missing META-INF/")
    for name in names:
        relative = PurePosixPath(name)
        if ".." in relative.parts or relative.is_absolute():
            raise RuntimeError(f"Unsafe archive path: {name}")
        target = destination.joinpath(*relative.parts)
        if name.endswith("/"):
            target.mkdir(parents=True, exist_ok=True)
        else:
            extract_member(archive, name, target)


def tool_python(script_name: str, repo_name: str) -> Path:
    return find_tool(
        script_name,
        [TOOLS / repo_name / script_name],
        suffix=".py",
    )


def run_sdat2img(transfer_list: Path, new_dat: Path, image: Path) -> None:
    script = tool_python("sdat2img.py", "sdat2img")
    run([sys.executable, str(script), str(transfer_list), str(new_dat), str(image)])


def unpack_transfer_list(archive: zipfile.ZipFile, partition: str, stage: Path) -> Path:
    compressed_name = f"{partition}.new.dat.br"
    transfer_name = f"{partition}.transfer.list"
    compressed = extract_named(archive, compressed_name, stage / compressed_name)
    transfer = extract_named(archive, transfer_name, stage / transfer_name)
    dat = stage / f"{partition}.new.dat"
    run([require_program("brotli"), "-d", "-f", str(compressed), "-o", str(dat)])
    image = stage / f"{partition}.img"
    run_sdat2img(transfer, dat, image)
    return image


def find_lpunpack() -> Path:
    direct = [
        TOOLS / "bin/lpunpack",
        TOOLS / "lpunpack/lpunpack",
        TOOLS / "lpunpack/partition_tools/lpunpack",
    ]
    for path in direct:
        if path.is_file() and os.access(path, os.X_OK):
            return path
    for path in TOOLS.rglob("lpunpack"):
        if path.is_file() and os.access(path, os.X_OK):
            return path
    raise RuntimeError("Could not find the lpunpack executable; run scripts/setup_tools.sh")


def find_payload_dumper() -> Path:
    candidates = [
        TOOLS / "bin/payload-dumper-go",
        TOOLS / "payload-dumper-go",
    ]
    for path in candidates:
        if path.is_file() and os.access(path, os.X_OK):
            return path
    raise RuntimeError(
        "payload.bin needs tools/bin/payload-dumper-go; run scripts/setup_tools.sh"
    )


def expand_sparse_image(image: Path, stage: Path) -> Path:
    with image.open("rb") as stream:
        magic = stream.read(4)
    if magic != bytes.fromhex("3aff26ed"):
        return image
    raw = stage / f"{image.stem}.raw.img"
    run([require_program("simg2img"), str(image), str(raw)])
    return raw


def extract_image_filesystem(image: Path, destination: Path, stage: Path) -> None:
    image = expand_sparse_image(image, stage)
    destination.mkdir(parents=True, exist_ok=True)
    fsck_erofs = shutil.which("fsck.erofs")
    if fsck_erofs:
        result = subprocess.run(
            [fsck_erofs, f"--extract={destination}", str(image)],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        if result.returncode == 0:
            return
        for child in destination.iterdir():
            if child.is_dir() and not child.is_symlink():
                shutil.rmtree(child)
            else:
                child.unlink()

    mount = require_program("mount")
    umount = require_program("umount")
    if os.geteuid() != 0:
        raise RuntimeError(
            f"{image} is not extractable as EROFS; ext4 extraction requires root/mount"
        )
    mountpoint = stage / f"mnt-{destination.name}"
    mountpoint.mkdir(parents=True, exist_ok=True)
    run([mount, "-o", "loop,ro,noload", str(image), str(mountpoint)])
    try:
        for child in mountpoint.iterdir():
            target = destination / child.name
            if child.is_dir() and not child.is_symlink():
                shutil.copytree(child, target, symlinks=True, dirs_exist_ok=True)
            elif child.is_symlink():
                if target.exists() or target.is_symlink():
                    target.unlink()
                target.symlink_to(os.readlink(child))
            else:
                shutil.copy2(child, target, follow_symlinks=False)
    finally:
        run([umount, str(mountpoint)])


def extract_super(archive: zipfile.ZipFile, stage: Path, images_dir: Path) -> None:
    super_image = extract_named(archive, "super.img", stage / "super.img")
    images_dir.mkdir(parents=True, exist_ok=True)
    run([str(find_lpunpack()), str(super_image), str(images_dir)])


def extract_payload(archive: zipfile.ZipFile, stage: Path, images_dir: Path) -> None:
    payload = extract_named(archive, "payload.bin", stage / "payload.bin")
    images_dir.mkdir(parents=True, exist_ok=True)
    run([str(find_payload_dumper()), "-o", str(images_dir), str(payload)])


def image_from_archive(
    archive: zipfile.ZipFile,
    partition: str,
    stage: Path,
    extracted_images: Path,
) -> Path:
    raw_candidates = [
        f"{partition}.img",
        f"{partition}_a.img",
        f"{partition}_b.img",
    ]
    for basename in raw_candidates:
        matches = members_by_basename(archive, basename)
        if matches:
            return extract_member(archive, matches[0], stage / basename)

    compressed_name = f"{partition}.new.dat.br"
    if members_by_basename(archive, compressed_name):
        return unpack_transfer_list(archive, partition, stage)

    if not extracted_images.exists():
        if members_by_basename(archive, "super.img"):
            extract_super(archive, stage, extracted_images)
        elif members_by_basename(archive, "payload.bin"):
            extract_payload(archive, stage, extracted_images)

    for basename in raw_candidates:
        candidate = extracted_images / basename
        if candidate.is_file():
            return candidate
    suffix_matches = sorted(extracted_images.glob(f"{partition}*.img"))
    if suffix_matches:
        return suffix_matches[0]
    raise RuntimeError(
        f"Could not locate {partition} image, .new.dat.br, super.img, or payload.bin"
    )


def read_patterns(path: Path) -> list[str]:
    if not path.is_file():
        raise RuntimeError(f"Debloat list not found: {path}")
    return [
        line.strip()
        for line in path.read_text(encoding="utf-8").splitlines()
        if line.strip() and not line.lstrip().startswith("#")
    ]


def directory_size(path: Path) -> str:
    result = subprocess.run(
        [require_program("du"), "-sh", str(path)],
        check=True,
        stdout=subprocess.PIPE,
        text=True,
    )
    return result.stdout.strip()


def debloat_tree(root: Path, patterns: list[str]) -> None:
    directories = sorted(
        (path for path in root.rglob("*") if path.is_dir() and not path.is_symlink()),
        key=lambda path: len(path.parts),
        reverse=True,
    )
    for path in directories:
        if any(fnmatch.fnmatchcase(path.name, pattern) for pattern in patterns):
            shutil.rmtree(path)
    for path in root.rglob("data-app"):
        if path.is_dir() and not path.is_symlink():
            for child in path.iterdir():
                if child.is_dir() and not child.is_symlink():
                    shutil.rmtree(child)
                elif child.is_dir() and child.is_symlink():
                    child.unlink()
                else:
                    child.unlink()


def merge_tree(source: Path, destination: Path) -> None:
    destination.mkdir(parents=True, exist_ok=True)
    shutil.copytree(source, destination, symlinks=True, dirs_exist_ok=True, copy_function=shutil.copy2)


def build(args: argparse.Namespace) -> None:
    if OUT.exists() and any(OUT.iterdir()):
        raise RuntimeError(
            f"{OUT} already contains files; move it aside or remove it before rebuilding"
        )
    OUT.mkdir(parents=True, exist_ok=True)
    base_zip = stage_archive("base", args.base_zip, args.base_url)
    port_zip = stage_archive("port", args.port_zip, args.port_url)
    stage = WORK / "stage"
    if stage.exists():
        shutil.rmtree(stage)
    stage.mkdir(parents=True)

    with zipfile.ZipFile(base_zip) as base:
        extract_named(base, "boot.img", OUT / "boot.img")
        extract_meta_inf(base, OUT / "META-INF")
        vendor_img = unpack_transfer_list(base, "vendor", stage / "base")
    extract_image_filesystem(vendor_img, OUT / "vendor", stage / "mount")

    with zipfile.ZipFile(port_zip) as port:
        image_dir = stage / "port-images"
        partition_images: dict[str, Path] = {}
        for partition in ("system", "product", "system_ext"):
            image = image_from_archive(port, partition, stage / partition, image_dir)
            partition_images[partition] = image
            extract_image_filesystem(
                image, OUT / partition, stage / f"mount-{partition}"
            )

    sizes = {name: image.stat().st_size for name, image in partition_images.items()}
    sizes["vendor"] = vendor_img.stat().st_size
    (OUT / "partition_sizes.json").write_text(json.dumps(sizes, indent=2) + "\n")

    trees = [OUT / "system", OUT / "product", OUT / "system_ext"]
    for tree in trees:
        print(f"Before cleanup: {directory_size(tree)}")
    patterns = read_patterns(ROOT / "scripts/debloat_list.txt")
    for tree in trees:
        debloat_tree(tree, patterns)
    for tree in trees:
        print(f"After cleanup:  {directory_size(tree)}")

    merge_tree(OUT / "product", OUT / "system/product")
    merge_tree(OUT / "system_ext", OUT / "system/system_ext")
    shutil.rmtree(OUT / "product")
    shutil.rmtree(OUT / "system_ext")
    print("Extracted and merged partitions under", OUT)


def patch_system_properties(image_dir: Path) -> None:
    props = sorted(image_dir.rglob("build.prop"))
    if not props:
        raise RuntimeError(f"No build.prop found under {image_dir}")
    run([sys.executable, str(ROOT / "scripts/patch_props.py"), "--system-dir", str(image_dir)])


def remove_asserts(updater_script: Path) -> None:
    import re

    text = updater_script.read_text(encoding="utf-8", errors="replace")
    text, count = re.subn(r"(?m)^[ \t]*assert\s*\(.*?;\s*(?:\r?\n|$)", "", text, flags=re.S)
    if count:
        updater_script.write_text(text, encoding="utf-8")
        print(f"Removed {count} updater assert statement(s).")
    else:
        print("No updater assert statements found.")


def make_ext4_image(directory: Path, image: Path, label: str, size_bytes: int) -> None:
    require_program("mke2fs")
    image.parent.mkdir(parents=True, exist_ok=True)
    with image.open("wb") as stream:
        stream.truncate(size_bytes)
    run(
        [
            require_program("mke2fs"),
            "-F",
            "-t",
            "ext4",
            "-b",
            "4096",
            "-L",
            label,
            "-m",
            "0",
            "-d",
            str(directory),
            str(image),
            str(size_bytes // 4096),
        ]
    )


def image_size(directory: Path, requested: int | None) -> int:
    if requested:
        if requested < 64 * 1024 * 1024:
            raise RuntimeError("Requested image size must be at least 64 MiB")
        return ((requested + 4095) // 4096) * 4096
    result = subprocess.run(
        [require_program("du"), "-sb", str(directory)],
        check=True,
        stdout=subprocess.PIPE,
        text=True,
    )
    content_size = int(result.stdout.split()[0])
    return ((content_size * 125 // 100 + 128 * 1024 * 1024 + 4095) // 4096) * 4096


def convert_to_dat(image: Path, partition: str, stage: Path) -> tuple[Path, Path, Path | None]:
    script = tool_python("img2sdat.py", "img2sdat")
    stage.mkdir(parents=True, exist_ok=True)
    run(
        [
            sys.executable,
            str(script),
            str(image),
            "-o",
            str(stage),
            "-v",
            "4",
            "-p",
            partition,
        ]
    )
    destination = stage / partition
    new_dat = destination / f"{partition}.new.dat"
    transfer = destination / f"{partition}.transfer.list"
    patch = destination / f"{partition}.patch.dat"
    if not new_dat.is_file() or not transfer.is_file():
        raise RuntimeError(f"img2sdat did not produce expected files for {partition}")
    compressed = destination / f"{partition}.new.dat.br"
    run([require_program("brotli"), "-f", str(new_dat), "-o", str(compressed)])
    return compressed, transfer, patch if patch.exists() else None


def package(args: argparse.Namespace) -> None:
    system = OUT / "system"
    vendor = OUT / "vendor"
    boot = OUT / "boot.img"
    meta = OUT / "META-INF"
    updater = meta / "com/google/android/updater-script"
    for path in (system, vendor, boot, meta):
        if not path.exists():
            raise RuntimeError(f"Required build output is missing: {path}")
    patch_system_properties(system)
    if not updater.is_file():
        raise RuntimeError(f"Updater script not found: {updater}")
    remove_asserts(updater)

    stage = WORK / "pack"
    if stage.exists():
        shutil.rmtree(stage)
    stage.mkdir(parents=True)
    sizes_file = OUT / "partition_sizes.json"
    old_sizes = json.loads(sizes_file.read_text()) if sizes_file.is_file() else {}
    # The source system image size predates merging product/system_ext and is
    # not a safe capacity estimate for the combined system filesystem.
    system_size = args.system_size_bytes
    vendor_size = args.vendor_size_bytes or old_sizes.get("vendor")
    system_image_size = image_size(system, system_size)
    vendor_image_size = image_size(vendor, vendor_size)

    system_img = stage / "system.img"
    vendor_img = stage / "vendor.img"
    make_ext4_image(system, system_img, "system", system_image_size)
    make_ext4_image(vendor, vendor_img, "vendor", vendor_image_size)
    system_files = convert_to_dat(system_img, "system", stage)
    vendor_files = convert_to_dat(vendor_img, "vendor", stage)

    OUTPUT.mkdir(parents=True, exist_ok=True)
    output_zip = OUTPUT / "PORT-onclite-signed.zip"
    if output_zip.exists() and not args.force:
        raise RuntimeError(f"{output_zip} exists; pass --force to replace it")
    if output_zip.exists():
        output_zip.unlink()

    with zipfile.ZipFile(output_zip, "w", allowZip64=True) as archive:
        archive.write(boot, "boot.img", compress_type=zipfile.ZIP_STORED)
        for root, dirs, files in os.walk(meta, followlinks=False):
            dirs.sort()
            files.sort()
            for filename in files:
                path = Path(root) / filename
                archive.write(
                    path,
                    path.relative_to(OUT).as_posix(),
                    compress_type=zipfile.ZIP_STORED,
                )
        for group in (system_files, vendor_files):
            for path in group:
                if path:
                    archive.write(path, path.name, compress_type=zipfile.ZIP_STORED)
    print(f"Created local ZIP: {output_zip} ({output_zip.stat().st_size} bytes)")
    print("The ZIP is unsigned; the requested filename does not imply a verified signature.")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    subparsers = parser.add_subparsers(dest="command", required=True)
    build_parser = subparsers.add_parser("build", help="extract and prepare local partitions")
    archive_arg(build_parser, "base")
    archive_arg(build_parser, "port")
    build_parser.set_defaults(function=build)

    pack_parser = subparsers.add_parser("pack", help="create a local transfer-list ZIP")
    pack_parser.add_argument("--system-size-bytes", type=int)
    pack_parser.add_argument("--vendor-size-bytes", type=int)
    pack_parser.add_argument("--force", action="store_true", help="replace existing output ZIP")
    pack_parser.set_defaults(function=package)
    args = parser.parse_args()
    try:
        args.function(args)
    except (OSError, RuntimeError, subprocess.CalledProcessError, zipfile.BadZipFile) as error:
        print(f"Error: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
