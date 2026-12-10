#!/usr/bin/env python3
"""Windows/macOS IPA repackager for KryptonOverhaul.dylib.

Injects a weak dylib load command into a 64-bit Mach-O executable (using
existing header padding), updates Info.plist with a distinct CFBundleIdentifier
and ProMotion/macOS/orientation flags, strips stale Apple signatures, and
packages Payload/<App>.app with proper POSIX executable permissions.
"""

from __future__ import annotations

import argparse
import hashlib
import plistlib
import shutil
import struct
import sys
import tempfile
import zipfile
from pathlib import Path
from typing import Any

from tools import ipa_triage

LC_LOAD_WEAK_DYLIB = 0x80000018
DYLIB_LOAD_CMDS = {
    0xC,         # LC_LOAD_DYLIB
    0xD,         # LC_ID_DYLIB
    0x80000018,  # LC_LOAD_WEAK_DYLIB
    0x8000001F,  # LC_REEXPORT_DYLIB
    0x20,        # LC_LAZY_LOAD_DYLIB
    0x80000023,  # LC_LOAD_UPWARD_DYLIB
}


class MachOInjectError(ValueError):
    """Raised when a Mach-O binary cannot safely accept an injected load command."""


def inject_weak_dylib_macho64(data: bytes, dylib_path: str) -> bytes:
    """Inject LC_LOAD_WEAK_DYLIB for `dylib_path` into a 64-bit LE Mach-O binary."""
    if len(data) < 32:
        raise MachOInjectError("Mach-O binary smaller than 32-byte header")

    magic, cputype, cpusubtype, filetype, ncmds, sizeofcmds, flags, reserved = struct.unpack_from(
        "<IIIIIIII", data, 0
    )
    if magic != ipa_triage.MH_MAGIC_64:
        raise MachOInjectError(f"Expected 64-bit LE Mach-O (0xFEEDFACF), got 0x{magic:08x}")

    hdr_end = 32 + sizeofcmds
    if hdr_end > len(data):
        raise MachOInjectError("Mach-O load commands overflow file")

    first_sec_off: int | None = None
    cursor = 32
    for idx in range(ncmds):
        if cursor + 8 > hdr_end:
            raise MachOInjectError(f"Load command #{idx} overflows sizeofcmds")
        cmd, cmdsize = struct.unpack_from("<II", data, cursor)
        if cmdsize < 8 or cursor + cmdsize > hdr_end:
            raise MachOInjectError(f"Invalid load command #{idx} size {cmdsize}")

        if cmd in DYLIB_LOAD_CMDS and cmdsize >= 24:
            name_off = struct.unpack_from("<I", data, cursor + 8)[0]
            if name_off < cmdsize:
                end = data.find(b"\x00", cursor + name_off, cursor + cmdsize)
                if end == -1:
                    end = cursor + cmdsize
                existing = data[cursor + name_off : end].decode("utf-8", errors="replace")
                if existing == dylib_path:
                    return data  # Idempotent: already injected

        if cmd == ipa_triage.LC_SEGMENT_64 and cmdsize >= 72:
            nsects = struct.unpack_from("<I", data, cursor + 64)[0]
            for s_idx in range(nsects):
                s_off = cursor + 72 + s_idx * 80
                if s_off + 80 > cursor + cmdsize:
                    break
                sec_offset = struct.unpack_from("<I", data, s_off + 48)[0]
                if sec_offset > 0:
                    if first_sec_off is None or sec_offset < first_sec_off:
                        first_sec_off = sec_offset

        cursor += cmdsize

    path_bytes = dylib_path.encode("utf-8") + b"\x00"
    raw_cmdsize = 24 + len(path_bytes)
    aligned_cmdsize = (raw_cmdsize + 7) & ~7
    pad_len = aligned_cmdsize - raw_cmdsize

    if first_sec_off is not None and (hdr_end + aligned_cmdsize) > first_sec_off:
        raise MachOInjectError(
            f"Insufficient header padding: need {aligned_cmdsize} bytes, have {first_sec_off - hdr_end}"
        )
    if (hdr_end + aligned_cmdsize) > len(data):
        raise MachOInjectError("Load command would exceed file length")

    new_cmd = (
        struct.pack(
            "<IIIIII",
            LC_LOAD_WEAK_DYLIB,
            aligned_cmdsize,
            24,          # name offset
            2,           # timestamp
            0x00010000,  # current_version 1.0.0
            0x00010000,  # compat_version 1.0.0
        )
        + path_bytes
        + (b"\x00" * pad_len)
    )

    out = bytearray(data)
    struct.pack_into("<II", out, 16, ncmds + 1, sizeofcmds + aligned_cmdsize)
    out[hdr_end : hdr_end + aligned_cmdsize] = new_cmd
    return bytes(out)


def patch_info_plist(
    plist_path: Path,
    bundle_id: str,
    display_name: str | None = None,
    enable_promotion: bool = True,
    enable_indirect_input: bool = True,
    enable_all_orientations: bool = True,
) -> dict[str, Any]:
    """Update Info.plist with a new CFBundleIdentifier and ProMotion/macOS/orientation keys."""
    plist_path = Path(plist_path)
    with open(plist_path, "rb") as f:
        pl = plistlib.load(f)

    old_bundle_id = pl.get("CFBundleIdentifier")
    pl["CFBundleIdentifier"] = bundle_id

    if display_name:
        pl["CFBundleDisplayName"] = display_name
        pl["CFBundleName"] = display_name

    # Update URL schemes matching the original bundle ID so deep links/OAuth stay consistent
    url_types = pl.get("CFBundleURLTypes")
    if isinstance(url_types, list) and old_bundle_id:
        for entry in url_types:
            if isinstance(entry, dict) and isinstance(entry.get("CFBundleURLSchemes"), list):
                entry["CFBundleURLSchemes"] = [
                    bundle_id if s == old_bundle_id else s for s in entry["CFBundleURLSchemes"]
                ]

    if enable_promotion:
        pl["CADisableMinimumFrameDurationOnPhone"] = True
    if enable_indirect_input:
        pl["UIApplicationSupportsIndirectInputEvents"] = True
    if enable_all_orientations:
        pl["UISupportedInterfaceOrientations"] = [
            "UIInterfaceOrientationPortrait",
            "UIInterfaceOrientationLandscapeLeft",
            "UIInterfaceOrientationLandscapeRight",
            "UIInterfaceOrientationPortraitUpsideDown",
        ]

    with open(plist_path, "wb") as f:
        plistlib.dump(pl, f, fmt=plistlib.FMT_XML)
    return pl


def _is_executable_bundle_member(rel_posix: str, main_exec_name: str) -> bool:
    if rel_posix == main_exec_name:
        return True
    if rel_posix.endswith(".dylib"):
        return True
    parts = rel_posix.split("/")
    if len(parts) >= 3 and parts[-2].endswith(".framework") and parts[-1] == parts[-2][:-10]:
        return True
    return False


def _sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def repack_app_to_ipa(
    source_app_dir: Path,
    dylib_path: Path,
    output_ipa: Path,
    bundle_id: str,
    display_name: str | None = None,
) -> dict[str, Any]:
    """Copy `source_app_dir` to staging, inject `dylib_path`, re-identify Info.plist, and zip to `output_ipa`."""
    source_app_dir = Path(source_app_dir)
    dylib_path = Path(dylib_path)
    output_ipa = Path(output_ipa)

    if not source_app_dir.is_dir():
        raise FileNotFoundError(f"Source .app directory not found: {source_app_dir}")
    if not dylib_path.is_file():
        raise FileNotFoundError(f"Dylib file not found: {dylib_path}")

    with tempfile.TemporaryDirectory() as tmp:
        tmp_path = Path(tmp)
        staged_app = tmp_path / "Payload" / source_app_dir.name
        shutil.copytree(source_app_dir, staged_app)

        # Strip stale Apple code signature & provisioning files before re-signing under new ID
        stale_sig = staged_app / "_CodeSignature"
        if stale_sig.exists():
            shutil.rmtree(stale_sig)
        for stale_file in ("embedded.mobileprovision", "cyan.entitlements"):
            p = staged_app / stale_file
            if p.is_file():
                p.unlink()

        pl = patch_info_plist(
            staged_app / "Info.plist",
            bundle_id=bundle_id,
            display_name=display_name,
        )
        exec_name = pl.get("CFBundleExecutable")
        if not exec_name:
            raise ValueError("Info.plist missing CFBundleExecutable")
        exec_path = staged_app / exec_name
        if not exec_path.is_file():
            raise FileNotFoundError(f"Main executable missing: {exec_path}")

        fw_dir = staged_app / "Frameworks"
        fw_dir.mkdir(parents=True, exist_ok=True)
        dest_dylib = fw_dir / dylib_path.name
        shutil.copy2(dylib_path, dest_dylib)

        injected_bytes = inject_weak_dylib_macho64(
            exec_path.read_bytes(), f"@rpath/{dylib_path.name}"
        )
        exec_path.write_bytes(injected_bytes)

        output_ipa.parent.mkdir(parents=True, exist_ok=True)
        payload_root = tmp_path / "Payload"
        with zipfile.ZipFile(output_ipa, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            for item in sorted(payload_root.rglob("*")):
                arcname = ("Payload/" + item.relative_to(payload_root).as_posix())
                if item.is_dir():
                    zinfo = zipfile.ZipInfo(arcname + "/")
                    zinfo.external_attr = (0o040755 << 16) | 0x10
                    zf.writestr(zinfo, b"")
                else:
                    rel_to_app = item.relative_to(staged_app).as_posix()
                    is_exec = _is_executable_bundle_member(rel_to_app, exec_name)
                    mode = 0o100755 if is_exec else 0o100644
                    zinfo = zipfile.ZipInfo(arcname)
                    zinfo.compress_type = zipfile.ZIP_DEFLATED
                    zinfo.external_attr = mode << 16
                    zf.writestr(zinfo, item.read_bytes())

    return {
        "output_ipa": str(output_ipa),
        "ipa_sha256": _sha256_file(output_ipa),
        "bundle_id": bundle_id,
        "display_name": pl.get("CFBundleDisplayName"),
        "injected_dylib": f"@rpath/{dylib_path.name}",
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Repackage an unpacked .app with KryptonOverhaul.dylib and a new CFBundleIdentifier."
    )
    parser.add_argument("source_app", type=Path, help="Path to unpacked <App>.app directory")
    parser.add_argument("--dylib", type=Path, required=True, help="Path to compiled .dylib to inject")
    parser.add_argument(
        "--bundle-id",
        type=str,
        required=True,
        help="New CFBundleIdentifier (e.g. com.krypton.alightmotion)",
    )
    parser.add_argument(
        "--display-name",
        type=str,
        default=None,
        help="Optional new CFBundleDisplayName",
    )
    parser.add_argument("--output", type=Path, required=True, help="Output .ipa path")
    args = parser.parse_args(argv)

    res = repack_app_to_ipa(
        source_app_dir=args.source_app,
        dylib_path=args.dylib,
        output_ipa=args.output,
        bundle_id=args.bundle_id,
        display_name=args.display_name,
    )
    print(f"Repacked IPA: {res['output_ipa']}")
    print(f"Bundle ID: {res['bundle_id']} (display: {res['display_name']})")
    print(f"Injected: {res['injected_dylib']}")
    print(f"SHA-256: {res['ipa_sha256']}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
