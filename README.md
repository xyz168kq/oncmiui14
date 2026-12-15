# oncmiui14

## Local OTA partition tooling

These scripts process recovery ZIPs supplied by the user and create a ZIP locally.
They do not publish or upload ROM files. Use only archives you are authorized to
modify, and verify device compatibility before flashing; generated images are not
signed even though the output filename contains `signed`.

On Debian/Ubuntu, install the open-source utilities and helper sources with:

```sh
scripts/setup_tools.sh
```

From the repository root, build from local archives or URLs:

```sh
scripts/build_port.sh --base-zip /path/to/base.zip --port-zip /path/to/port.zip
# or
scripts/build_port.sh --base-url https://example.invalid/base.zip \
  --port-url https://example.invalid/port.zip
```

The script extracts to `work/out/`, applies the patterns in
`scripts/debloat_list.txt`, clears `data-app/`, and merges `product` and
`system_ext` into `system`. It refuses to overwrite a non-empty `work/out/`.
Ext4 extraction mounts images read-only and therefore requires root; EROFS
extraction uses `fsck.erofs`.

Patch system properties and create the local ZIP:

```sh
scripts/patch_props.py
scripts/pack_zip.sh
```

The packer accepts `--system-size-bytes` and `--vendor-size-bytes` when the
target partition capacities are known, and `--force` to replace an existing
`output/PORT-onclite-signed.zip`. Otherwise it estimates filesystem image sizes
from the extracted directory contents. Review the updater metadata, partition
sizes, file contexts, and device-specific flashing requirements before use.