#!/usr/bin/env python3
"""Windows-friendly static triage tool for iOS .ipa and .app bundles.

Provides pure-function Mach-O, Info.plist, and bundle inspection helpers
using only the Python 3.12 standard library, plus a CLI for generating
structured JSON reports, symbol lists, and Obsidian inventory notes.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import plistlib
import re
import shutil
import struct
import sys
import uuid
import zipfile
from pathlib import Path
from typing import Any

# Mach-O magic numbers
MH_MAGIC = 0xFEEDFACE
MH_CIGAM = 0xCEFAEDFE
MH_MAGIC_64 = 0xFEEDFACF
MH_CIGAM_64 = 0xCFFAEDFE
FAT_MAGIC = 0xCAFEBABE
FAT_CIGAM = 0xBEBAFECA
FAT_MAGIC_64 = 0xCAFEBABF
FAT_CIGAM_64 = 0xBFBAFECA

# Load command constants
LC_REQ_DYLD = 0x80000000
LC_SEGMENT = 0x1
LC_UUID = 0x1B
LC_SEGMENT_64 = 0x19
LC_CODE_SIGNATURE = 0x1D
LC_ENCRYPTION_INFO = 0x21
LC_VERSION_MIN_MACOSX = 0x24
LC_VERSION_MIN_IPHONEOS = 0x25
LC_ENCRYPTION_INFO_64 = 0x2C
LC_BUILD_VERSION = 0x32
LC_LOAD_DYLIB = 0xC
LC_ID_DYLIB = 0xD
LC_LOAD_WEAK_DYLIB = 0x18 | LC_REQ_DYLD
LC_RPATH = 0x1C | LC_REQ_DYLD
LC_REEXPORT_DYLIB = 0x1F | LC_REQ_DYLD
LC_LAZY_LOAD_DYLIB = 0x20
LC_LOAD_UPWARD_DYLIB = 0x23 | LC_REQ_DYLD

DYLIB_COMMANDS = {
    LC_LOAD_DYLIB: "LC_LOAD_DYLIB",
    LC_ID_DYLIB: "LC_ID_DYLIB",
    LC_LOAD_WEAK_DYLIB: "LC_LOAD_WEAK_DYLIB",
    LC_REEXPORT_DYLIB: "LC_REEXPORT_DYLIB",
    LC_LAZY_LOAD_DYLIB: "LC_LAZY_LOAD_DYLIB",
    LC_LOAD_UPWARD_DYLIB: "LC_LOAD_UPWARD_DYLIB",
}

# Code signature constants (always big-endian)
CSMAGIC_EMBEDDED_SIGNATURE = 0xFADE0CC0
CSMAGIC_EMBEDDED_ENTITLEMENTS = 0xFADE7171

# CPU types
CPU_ARCH_ABI64 = 0x01000000
CPU_ARCH_ABI64_32 = 0x02000000
CPU_TYPE_X86 = 7
CPU_TYPE_X86_64 = CPU_TYPE_X86 | CPU_ARCH_ABI64
CPU_TYPE_ARM = 12
CPU_TYPE_ARM64 = CPU_TYPE_ARM | CPU_ARCH_ABI64
CPU_TYPE_ARM64_32 = CPU_TYPE_ARM | CPU_ARCH_ABI64_32

FILETYPE_NAMES = {
    1: "MH_OBJECT",
    2: "MH_EXECUTE",
    3: "MH_FVMLIB",
    4: "MH_CORE",
    5: "MH_PRELOAD",
    6: "MH_DYLIB",
    7: "MH_DYLINKER",
    8: "MH_BUNDLE",
    9: "MH_DYLIB_STUB",
    10: "MH_DSYM",
    11: "MH_KEXT_BUNDLE",
}

PLATFORM_NAMES = {
    1: "macOS",
    2: "iOS",
    3: "tvOS",
    4: "watchOS",
    5: "bridgeOS",
    6: "MacCatalyst",
    7: "iOSSimulator",
    8: "tvOSSimulator",
    9: "watchOSSimulator",
    10: "DriverKit",
    11: "visionOS",
    12: "visionOSSimulator",
}

DOMAIN_KEYWORDS = (
    "Timeline",
    "Layer",
    "Keyframe",
    "Effect",
    "Render",
    "Metal",
    "Engine",
    "Export",
    "Audio",
    "Video",
    "Mask",
    "Camera",
    "3D",
    "Project",
    "Editor",
    "Canvas",
    "Panel",
    "Inspector",
)

NOTABLE_ASSET_EXTENSIONS = (
    ".metallib",
    ".metal",
    ".glsl",
    ".fsh",
    ".vsh",
    ".storyboardc",
    ".nib",
    ".car",
    ".tflite",
    ".mlmodelc",
    ".xml",
    ".json",
    ".wasm",
)


class MachOParseError(ValueError):
    """Raised when a Mach-O header, load command, or blob is truncated or malformed."""


def _arch_name(cputype: int, cpusubtype: int) -> str:
    masked_sub = cpusubtype & 0x00FFFFFF
    if cputype == CPU_TYPE_ARM64:
        if masked_sub == 2:
            return "arm64e"
        return "arm64"
    if cputype == CPU_TYPE_ARM64_32:
        return "arm64_32"
    if cputype == CPU_TYPE_ARM:
        if masked_sub == 9:
            return "armv7"
        if masked_sub == 11:
            return "armv7s"
        return f"arm({masked_sub})"
    if cputype == CPU_TYPE_X86_64:
        return "x86_64"
    if cputype == CPU_TYPE_X86:
        return "x86"
    return f"0x{cputype:x}:0x{masked_sub:x}"


def _unpack_version_xyz(val: int) -> str:
    major = (val >> 16) & 0xFFFF
    minor = (val >> 8) & 0xFF
    patch = val & 0xFF
    return f"{major}.{minor}.{patch}"


def _read_cstr(blob: bytes, offset: int) -> str:
    if offset < 0 or offset >= len(blob):
        raise MachOParseError(f"String offset {offset} out of bounds (len={len(blob)})")
    end = blob.find(b"\x00", offset)
    if end == -1:
        end = len(blob)
    return blob[offset:end].decode("utf-8", errors="replace")


def _parse_cstr_table(section_bytes: bytes) -> list[str]:
    if not section_bytes:
        return []
    items = []
    for raw in section_bytes.split(b"\x00"):
        if raw:
            items.append(raw.decode("utf-8", errors="replace"))
    return items


def _extract_entitlements(sig_blob: bytes) -> str | None:
    if len(sig_blob) < 12:
        raise MachOParseError("Code signature SuperBlob truncated")
    magic, length, count = struct.unpack_from(">III", sig_blob, 0)
    if magic != CSMAGIC_EMBEDDED_SIGNATURE:
        return None
    if length > len(sig_blob):
        raise MachOParseError(
            f"Code signature SuperBlob length {length} exceeds slice signature size {len(sig_blob)}"
        )
    index_end = 12 + count * 8
    if index_end > length:
        raise MachOParseError("Code signature BlobIndex table overflows SuperBlob")

    for i in range(count):
        _slot_type, offset = struct.unpack_from(">II", sig_blob, 12 + i * 8)
        if offset + 8 > length:
            raise MachOParseError(f"Code signature blob #{i} offset {offset} out of bounds")
        b_magic, b_len = struct.unpack_from(">II", sig_blob, offset)
        if b_len < 8 or offset + b_len > length:
            raise MachOParseError(f"Code signature blob #{i} length {b_len} out of bounds")
        if b_magic == CSMAGIC_EMBEDDED_ENTITLEMENTS:
            return sig_blob[offset + 8 : offset + b_len].decode("utf-8", errors="replace")
    return None


def _parse_thin_slice(data: bytes, base_offset: int = 0) -> dict[str, Any]:
    if len(data) < 4:
        raise MachOParseError("Mach-O slice smaller than 4-byte magic")

    magic_be = struct.unpack_from(">I", data, 0)[0]
    magic_le = struct.unpack_from("<I", data, 0)[0]

    if magic_le == MH_MAGIC_64:
        endian, is_64 = "<", True
    elif magic_be == MH_MAGIC_64:
        endian, is_64 = ">", True
    elif magic_le == MH_MAGIC:
        endian, is_64 = "<", False
    elif magic_be == MH_MAGIC:
        endian, is_64 = ">", False
    else:
        raise MachOParseError(f"Unrecognized Mach-O magic at offset {base_offset}: 0x{magic_le:08x}")

    header_size = 32 if is_64 else 28
    if len(data) < header_size:
        raise MachOParseError(f"Truncated Mach-O header (len={len(data)}, need={header_size})")

    if is_64:
        _magic, cputype, cpusubtype, filetype, ncmds, sizeofcmds, flags, _reserved = struct.unpack_from(
            f"{endian}IIIIIIII", data, 0
        )
    else:
        _magic, cputype, cpusubtype, filetype, ncmds, sizeofcmds, flags = struct.unpack_from(
            f"{endian}IIIIIII", data, 0
        )

    cmds_end = header_size + sizeofcmds
    if cmds_end > len(data):
        raise MachOParseError(
            f"Load commands overflow slice (cmds_end={cmds_end}, slice_len={len(data)})"
        )

    result: dict[str, Any] = {
        "arch": _arch_name(cputype, cpusubtype),
        "cputype": cputype,
        "cpusubtype": cpusubtype,
        "is_64": is_64,
        "filetype": FILETYPE_NAMES.get(filetype, f"0x{filetype:x}"),
        "flags": flags,
        "uuid": None,
        "encryption": None,
        "is_encrypted": False,
        "build_versions": [],
        "dylibs": [],
        "rpaths": [],
        "segments": [],
        "entitlements_xml": None,
        "objc": {
            "skipped_encrypted": False,
            "class_count": 0,
            "class_list_count": 0,
            "selector_count": 0,
            "classes": [],
            "selectors": [],
            "domain_classes": {},
        },
        "swift": {
            "skipped_encrypted": False,
            "type_descriptor_count": 0,
            "reflstr_size": 0,
        },
    }

    sections_by_key: dict[tuple[str, str], dict[str, Any]] = {}
    sig_offset_size: tuple[int, int] | None = None

    cursor = header_size
    for idx in range(ncmds):
        if cursor + 8 > cmds_end:
            raise MachOParseError(f"Load command #{idx} header overflows sizeofcmds")
        cmd, cmdsize = struct.unpack_from(f"{endian}II", data, cursor)
        if cmdsize < 8 or cursor + cmdsize > cmds_end:
            raise MachOParseError(
                f"Load command #{idx} (0x{cmd:x}) has invalid cmdsize={cmdsize} at {cursor}"
            )
        cmd_blob = data[cursor : cursor + cmdsize]

        if cmd == LC_UUID:
            if cmdsize < 24:
                raise MachOParseError("LC_UUID too small")
            result["uuid"] = str(uuid.UUID(bytes=cmd_blob[8:24])).upper()

        elif cmd == LC_ENCRYPTION_INFO_64:
            if cmdsize < 24:
                raise MachOParseError("LC_ENCRYPTION_INFO_64 too small")
            cryptoff, cryptsize, cryptid, _pad = struct.unpack_from(f"{endian}IIII", cmd_blob, 8)
            result["encryption"] = {
                "cryptoff": cryptoff,
                "cryptsize": cryptsize,
                "cryptid": cryptid,
            }
            result["is_encrypted"] = cryptid != 0

        elif cmd == LC_ENCRYPTION_INFO:
            if cmdsize < 20:
                raise MachOParseError("LC_ENCRYPTION_INFO too small")
            cryptoff, cryptsize, cryptid = struct.unpack_from(f"{endian}III", cmd_blob, 8)
            result["encryption"] = {
                "cryptoff": cryptoff,
                "cryptsize": cryptsize,
                "cryptid": cryptid,
            }
            result["is_encrypted"] = cryptid != 0

        elif cmd == LC_BUILD_VERSION:
            if cmdsize < 24:
                raise MachOParseError("LC_BUILD_VERSION too small")
            platform, minos, sdk, _ntools = struct.unpack_from(f"{endian}IIII", cmd_blob, 8)
            result["build_versions"].append(
                {
                    "platform": PLATFORM_NAMES.get(platform, f"platform_{platform}"),
                    "minos": _unpack_version_xyz(minos),
                    "sdk": _unpack_version_xyz(sdk),
                }
            )

        elif cmd in (LC_VERSION_MIN_IPHONEOS, LC_VERSION_MIN_MACOSX):
            if cmdsize < 16:
                raise MachOParseError("LC_VERSION_MIN_* too small")
            version, sdk = struct.unpack_from(f"{endian}II", cmd_blob, 8)
            plat = "iOS" if cmd == LC_VERSION_MIN_IPHONEOS else "macOS"
            result["build_versions"].append(
                {
                    "platform": plat,
                    "minos": _unpack_version_xyz(version),
                    "sdk": _unpack_version_xyz(sdk),
                }
            )

        elif cmd in DYLIB_COMMANDS:
            if cmdsize < 24:
                raise MachOParseError(f"{DYLIB_COMMANDS[cmd]} too small")
            name_off, _ts, cur_ver, compat_ver = struct.unpack_from(f"{endian}IIII", cmd_blob, 8)
            dylib_name = _read_cstr(cmd_blob, name_off)
            result["dylibs"].append(
                {
                    "command": DYLIB_COMMANDS[cmd],
                    "path": dylib_name,
                    "current_version": _unpack_version_xyz(cur_ver),
                    "compatibility_version": _unpack_version_xyz(compat_ver),
                }
            )

        elif cmd == LC_RPATH:
            if cmdsize < 12:
                raise MachOParseError("LC_RPATH too small")
            path_off = struct.unpack_from(f"{endian}I", cmd_blob, 8)[0]
            result["rpaths"].append(_read_cstr(cmd_blob, path_off))

        elif cmd == LC_CODE_SIGNATURE:
            if cmdsize < 16:
                raise MachOParseError("LC_CODE_SIGNATURE too small")
            dataoff, datasize = struct.unpack_from(f"{endian}II", cmd_blob, 8)
            if dataoff + datasize > len(data):
                raise MachOParseError(
                    f"LC_CODE_SIGNATURE range [{dataoff}, {dataoff + datasize}) exceeds slice len {len(data)}"
                )
            sig_offset_size = (dataoff, datasize)

        elif cmd == LC_SEGMENT_64:
            if cmdsize < 72:
                raise MachOParseError("LC_SEGMENT_64 too small")
            segname_raw, vmaddr, vmsize, fileoff, filesize, _maxprot, _initprot, nsects, _sflags = (
                struct.unpack_from(f"{endian}16sQQQQIIII", cmd_blob, 8)
            )
            segname = segname_raw.split(b"\x00", 1)[0].decode("utf-8", errors="replace")
            expected_size = 72 + nsects * 80
            if cmdsize < expected_size:
                raise MachOParseError(
                    f"LC_SEGMENT_64 {segname} truncated (cmdsize={cmdsize}, need={expected_size})"
                )
            seg_sections = []
            for s_idx in range(nsects):
                s_off = 72 + s_idx * 80
                sectname_raw, s_segname_raw, s_addr, s_size, s_offset, _align, _reloff, _nreloc, _s_flags = (
                    struct.unpack_from(f"{endian}16s16sQQIIIII", cmd_blob, s_off)
                )
                sectname = sectname_raw.split(b"\x00", 1)[0].decode("utf-8", errors="replace")
                s_segname = s_segname_raw.split(b"\x00", 1)[0].decode("utf-8", errors="replace")
                if s_size > 0 and s_offset != 0 and (s_offset + s_size > len(data)):
                    raise MachOParseError(
                        f"Section {s_segname},{sectname} range [{s_offset}, {s_offset + s_size}) exceeds slice len {len(data)}"
                    )
                sec_info = {
                    "segname": s_segname,
                    "sectname": sectname,
                    "addr": s_addr,
                    "size": s_size,
                    "offset": s_offset,
                }
                seg_sections.append(sec_info)
                sections_by_key[(s_segname, sectname)] = sec_info

            result["segments"].append(
                {
                    "segname": segname,
                    "vmaddr": vmaddr,
                    "vmsize": vmsize,
                    "fileoff": fileoff,
                    "filesize": filesize,
                    "sections": seg_sections,
                }
            )

        elif cmd == LC_SEGMENT:
            if cmdsize < 56:
                raise MachOParseError("LC_SEGMENT too small")
            segname_raw, vmaddr, vmsize, fileoff, filesize, _maxprot, _initprot, nsects, _sflags = (
                struct.unpack_from(f"{endian}16sIIIIIIII", cmd_blob, 8)
            )
            segname = segname_raw.split(b"\x00", 1)[0].decode("utf-8", errors="replace")
            expected_size = 56 + nsects * 68
            if cmdsize < expected_size:
                raise MachOParseError(
                    f"LC_SEGMENT {segname} truncated (cmdsize={cmdsize}, need={expected_size})"
                )
            seg_sections = []
            for s_idx in range(nsects):
                s_off = 56 + s_idx * 68
                sectname_raw, s_segname_raw, s_addr, s_size, s_offset, _align, _reloff, _nreloc, _s_flags = (
                    struct.unpack_from(f"{endian}16s16sIIIIIII", cmd_blob, s_off)
                )
                sectname = sectname_raw.split(b"\x00", 1)[0].decode("utf-8", errors="replace")
                s_segname = s_segname_raw.split(b"\x00", 1)[0].decode("utf-8", errors="replace")
                if s_size > 0 and s_offset != 0 and (s_offset + s_size > len(data)):
                    raise MachOParseError(
                        f"Section {s_segname},{sectname} range [{s_offset}, {s_offset + s_size}) exceeds slice len {len(data)}"
                    )
                sec_info = {
                    "segname": s_segname,
                    "sectname": sectname,
                    "addr": s_addr,
                    "size": s_size,
                    "offset": s_offset,
                }
                seg_sections.append(sec_info)
                sections_by_key[(s_segname, sectname)] = sec_info

            result["segments"].append(
                {
                    "segname": segname,
                    "vmaddr": vmaddr,
                    "vmsize": vmsize,
                    "fileoff": fileoff,
                    "filesize": filesize,
                    "sections": seg_sections,
                }
            )

        cursor += cmdsize

    if sig_offset_size is not None:
        s_off, s_size = sig_offset_size
        result["entitlements_xml"] = _extract_entitlements(data[s_off : s_off + s_size])

    if result["is_encrypted"]:
        result["objc"]["skipped_encrypted"] = True
        result["swift"]["skipped_encrypted"] = True
        return result

    # Extract ObjC metadata when unencrypted
    cls_sec = sections_by_key.get(("__TEXT", "__objc_classname"))
    if cls_sec and cls_sec["size"] > 0 and cls_sec["offset"] > 0:
        raw = data[cls_sec["offset"] : cls_sec["offset"] + cls_sec["size"]]
        classes = _parse_cstr_table(raw)
        result["objc"]["classes"] = classes
        result["objc"]["class_count"] = len(classes)
        domain_map: dict[str, list[str]] = {}
        for kw in DOMAIN_KEYWORDS:
            kw_lower = kw.lower()
            matches = [c for c in classes if kw_lower in c.lower()]
            if matches:
                domain_map[kw] = matches
        result["objc"]["domain_classes"] = domain_map

    meth_sec = sections_by_key.get(("__TEXT", "__objc_methname"))
    if meth_sec and meth_sec["size"] > 0 and meth_sec["offset"] > 0:
        raw = data[meth_sec["offset"] : meth_sec["offset"] + meth_sec["size"]]
        selectors = _parse_cstr_table(raw)
        result["objc"]["selectors"] = selectors
        result["objc"]["selector_count"] = len(selectors)

    for seg_candidate in ("__DATA_CONST", "__DATA"):
        clslist_sec = sections_by_key.get((seg_candidate, "__objc_classlist"))
        if clslist_sec and clslist_sec["size"] > 0:
            ptr_size = 8 if is_64 else 4
            result["objc"]["class_list_count"] = clslist_sec["size"] // ptr_size
            break

    swift_types_sec = sections_by_key.get(("__TEXT", "__swift5_types"))
    if swift_types_sec:
        result["swift"]["type_descriptor_count"] = swift_types_sec["size"] // 4

    swift_refl_sec = sections_by_key.get(("__TEXT", "__swift5_reflstr"))
    if swift_refl_sec:
        result["swift"]["reflstr_size"] = swift_refl_sec["size"]

    if is_64:
        result["objc"]["classdump"] = parse_objc_classlist(data, result["segments"], is_64=True)
    result["swift"]["types"] = parse_swift5_types(data, result["segments"])

    return result


def _vm_to_file(vm: int, segments: list[dict[str, Any]]) -> int | None:
    """Map a Mach-O VM address to a slice file offset using parsed segments."""
    for seg in segments:
        start = seg["vmaddr"]
        end = start + seg["filesize"]
        if start <= vm < end:
            return seg["fileoff"] + (vm - start)
    return None


def _file_to_vm(file_off: int, segments: list[dict[str, Any]]) -> int | None:
    """Map a slice file offset to a Mach-O VM address using parsed segments."""
    for seg in segments:
        start = seg["fileoff"]
        end = start + seg["filesize"]
        if start <= file_off < end:
            return seg["vmaddr"] + (file_off - start)
    return None


def _decode_chained_ptr64(val: int, text_vmaddr: int, segments: list[dict[str, Any]]) -> int:
    """Decode a DYLD_CHAINED_PTR_64 (or raw 64-bit) pointer into a slice VM address."""
    if val == 0 or ((val >> 63) & 1):
        return 0
    target = val & 0xFFFFFFFFF
    if target == 0:
        return 0
    if text_vmaddr != 0 and target < text_vmaddr:
        candidate = text_vmaddr + target
        if _vm_to_file(candidate, segments) is not None:
            return candidate
    return target


def _safe_cstr_at(data: bytes, file_off: int | None, max_len: int = 512) -> str | None:
    if file_off is None or file_off < 0 or file_off >= len(data):
        return None
    end = data.find(b"\x00", file_off)
    if end == -1 or (end - file_off) > max_len:
        return None
    return data[file_off:end].decode("utf-8", errors="replace")


def parse_swift5_types(data: bytes, segments: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Parse Swift5 nominal type descriptors from __TEXT,__swift5_types."""
    swift_sec = None
    for seg in segments:
        for sec in seg["sections"]:
            if sec["segname"] == "__TEXT" and sec["sectname"] == "__swift5_types":
                swift_sec = sec
                break
        if swift_sec:
            break

    if not swift_sec or swift_sec["size"] < 4 or swift_sec["offset"] <= 0:
        return []

    off = swift_sec["offset"]
    count = swift_sec["size"] // 4
    kind_names = {16: "class", 17: "struct", 18: "enum"}
    types: list[dict[str, Any]] = []

    for i in range(count):
        pos = off + i * 4
        if pos + 4 > len(data):
            break
        rel = struct.unpack_from("<i", data, pos)[0]
        desc_off = pos + rel
        if desc_off < 0 or desc_off + 16 > len(data):
            continue
        flags, parent_rel, name_rel = struct.unpack_from("<Iii", data, desc_off)
        kind = flags & 0x1F
        name = _safe_cstr_at(data, (desc_off + 8) + name_rel)
        if not name:
            continue
        parent_name = ""
        if parent_rel != 0:
            p_off = (desc_off + 4) + parent_rel
            if 0 <= p_off and p_off + 12 <= len(data):
                p_flags, _pp_rel, p_name_rel = struct.unpack_from("<Iii", data, p_off)
                if (p_flags & 0x1F) in (0, 16, 17, 18):
                    pn = _safe_cstr_at(data, (p_off + 8) + p_name_rel)
                    if pn:
                        parent_name = pn
        types.append(
            {
                "kind": kind_names.get(kind, f"kind_{kind}"),
                "parent": parent_name,
                "name": name,
                "file_offset": desc_off,
                "vm_addr": _file_to_vm(desc_off, segments),
            }
        )
    return types


def parse_objc_classlist(
    data: bytes, segments: list[dict[str, Any]], is_64: bool = True
) -> list[dict[str, Any]]:
    """Parse __objc_classlist classes and their method IMPs (supports DYLD_CHAINED_PTR_64 & relative methods)."""
    if not is_64:
        return []

    clslist_sec = None
    for seg_candidate in ("__DATA_CONST", "__DATA"):
        for seg in segments:
            if seg["segname"] != seg_candidate:
                continue
            for sec in seg["sections"]:
                if sec["sectname"] == "__objc_classlist":
                    clslist_sec = sec
                    break
            if clslist_sec:
                break
        if clslist_sec:
            break

    if not clslist_sec or clslist_sec["size"] < 8 or clslist_sec["offset"] <= 0:
        return []

    text_seg = next((s for s in segments if s["segname"] == "__TEXT"), None)
    text_vmaddr = text_seg["vmaddr"] if text_seg else 0
    data_const_vmaddr = min(
        (s["vmaddr"] for s in segments if s["segname"] in ("__DATA_CONST", "__DATA")),
        default=0,
    )

    count = clslist_sec["size"] // 8
    classes: list[dict[str, Any]] = []

    for i in range(count):
        entry_off = clslist_sec["offset"] + i * 8
        if entry_off + 8 > len(data):
            break
        raw_ptr = struct.unpack_from("<Q", data, entry_off)[0]
        cls_vm = _decode_chained_ptr64(raw_ptr, text_vmaddr, segments)
        cls_off = _vm_to_file(cls_vm, segments)
        if cls_off is None or cls_off + 40 > len(data):
            continue

        data_bits = struct.unpack_from("<Q", data, cls_off + 32)[0]
        ro_vm = _decode_chained_ptr64(data_bits, text_vmaddr, segments) & ~0x7
        ro_off = _vm_to_file(ro_vm, segments)
        if ro_off is None or ro_off + 48 > len(data):
            continue

        name_ptr, meth_ptr = struct.unpack_from("<QQ", data, ro_off + 24)
        cls_name = _safe_cstr_at(
            data, _vm_to_file(_decode_chained_ptr64(name_ptr, text_vmaddr, segments), segments)
        )
        if not cls_name:
            continue

        methods: list[dict[str, Any]] = []
        meth_vm = _decode_chained_ptr64(meth_ptr, text_vmaddr, segments)
        meth_off = _vm_to_file(meth_vm, segments) if meth_vm else None
        if meth_off is not None and meth_off + 8 <= len(data):
            entsize_flags, mcount = struct.unpack_from("<II", data, meth_off)
            is_relative = bool(entsize_flags & 0x80000000)
            is_direct_sel = bool(entsize_flags & 0x40000000)
            entsize = entsize_flags & 0xFFFF
            if is_relative and entsize == 12 and mcount < 4000:
                for m in range(mcount):
                    moff = meth_off + 8 + m * 12
                    mvm = meth_vm + 8 + m * 12
                    if moff + 12 > len(data):
                        break
                    n_rel, _t_rel, imp_rel = struct.unpack_from("<iii", data, moff)
                    sel_ptr_vm = mvm + n_rel
                    sel_ptr_off = _vm_to_file(sel_ptr_vm, segments)
                    sel_name: str | None = None
                    if sel_ptr_off is not None:
                        if not is_direct_sel and data_const_vmaddr and sel_ptr_vm >= data_const_vmaddr:
                            if sel_ptr_off + 8 <= len(data):
                                sval = struct.unpack_from("<Q", data, sel_ptr_off)[0]
                                sel_name = _safe_cstr_at(
                                    data,
                                    _vm_to_file(
                                        _decode_chained_ptr64(sval, text_vmaddr, segments), segments
                                    ),
                                )
                        else:
                            sel_name = _safe_cstr_at(data, sel_ptr_off)
                    imp_vm = mvm + 8 + imp_rel
                    if sel_name:
                        methods.append({"selector": sel_name, "imp_vm": imp_vm})
            elif not is_relative and entsize == 24 and mcount < 4000:
                for m in range(mcount):
                    moff = meth_off + 8 + m * 24
                    if moff + 24 > len(data):
                        break
                    n_p, _t_p, imp_p = struct.unpack_from("<QQQ", data, moff)
                    sel_name = _safe_cstr_at(
                        data, _vm_to_file(_decode_chained_ptr64(n_p, text_vmaddr, segments), segments)
                    )
                    if sel_name:
                        methods.append(
                            {
                                "selector": sel_name,
                                "imp_vm": _decode_chained_ptr64(imp_p, text_vmaddr, segments),
                            }
                        )

        classes.append(
            {
                "name": cls_name,
                "class_vm": cls_vm,
                "method_count": len(methods),
                "methods": methods,
            }
        )
    return classes


def parse_metallib_identifiers(metallib_path: Path) -> dict[str, Any]:
    """Verify MTLB magic and extract ASCII shader/kernel identifiers from a .metallib file."""
    metallib_path = Path(metallib_path)
    raw = metallib_path.read_bytes()
    if len(raw) < 4 or raw[:4] != b"MTLB":
        raise MachOParseError(f"Invalid metallib magic in {metallib_path}")
    ids = sorted(
        set(
            m.decode("ascii")
            for m in re.findall(rb"[A-Za-z_][A-Za-z0-9_]{4,64}", raw)
        )
    )
    return {"path": metallib_path.name, "size": len(raw), "identifier_count": len(ids), "identifiers": ids}


def parse_macho_bytes(data: bytes) -> dict[str, Any]:
    """Parse a thin or fat/universal Mach-O binary from raw bytes."""
    if len(data) < 8:
        raise MachOParseError(f"Mach-O data too short ({len(data)} bytes)")

    magic_be = struct.unpack_from(">I", data, 0)[0]
    if magic_be in (FAT_MAGIC, FAT_MAGIC_64):
        is_fat64 = magic_be == FAT_MAGIC_64
        nfat_arch = struct.unpack_from(">I", data, 4)[0]
        entry_size = 32 if is_fat64 else 20
        table_end = 8 + nfat_arch * entry_size
        if table_end > len(data):
            raise MachOParseError("Fat header arch table overflows file")

        slices = []
        for i in range(nfat_arch):
            off = 8 + i * entry_size
            if is_fat64:
                _cputype, _cpusubtype, slice_off, slice_size, _align, _res = struct.unpack_from(
                    ">IIQQII", data, off
                )
            else:
                _cputype, _cpusubtype, slice_off, slice_size, _align = struct.unpack_from(
                    ">IIIII", data, off
                )
            if slice_off + slice_size > len(data):
                raise MachOParseError(
                    f"Fat slice #{i} range [{slice_off}, {slice_off + slice_size}) exceeds file len {len(data)}"
                )
            slices.append(_parse_thin_slice(data[slice_off : slice_off + slice_size], slice_off))

        return {"is_fat": True, "slice_count": len(slices), "slices": slices}

    return {"is_fat": False, "slice_count": 1, "slices": [_parse_thin_slice(data, 0)]}


def safe_extract_ipa(ipa_path: Path, dest_dir: Path) -> Path:
    """Safely extract an .ipa archive (with Zip Slip protection) and return Payload/<App>.app."""
    ipa_path = Path(ipa_path)
    dest_dir = Path(dest_dir)
    if not ipa_path.is_file():
        raise FileNotFoundError(f"IPA file not found: {ipa_path}")

    dest_resolved = dest_dir.resolve()
    dest_resolved.mkdir(parents=True, exist_ok=True)

    with zipfile.ZipFile(ipa_path, "r") as zf:
        for info in zf.infolist():
            member_path = (dest_resolved / info.filename).resolve()
            try:
                member_path.relative_to(dest_resolved)
            except ValueError as exc:
                raise ValueError(f"Zip Slip path traversal blocked: {info.filename}") from exc

        for info in zf.infolist():
            target = (dest_resolved / info.filename).resolve()
            if info.is_dir():
                target.mkdir(parents=True, exist_ok=True)
            else:
                target.parent.mkdir(parents=True, exist_ok=True)
                with zf.open(info, "r") as src, open(target, "wb") as dst:
                    shutil.copyfileobj(src, dst)

    payload_dir = dest_resolved / "Payload"
    if not payload_dir.is_dir():
        raise FileNotFoundError(f"Missing Payload/ directory after extracting {ipa_path}")

    apps = sorted(p for p in payload_dir.iterdir() if p.is_dir() and p.name.endswith(".app"))
    if not apps:
        raise FileNotFoundError(f"No .app bundle found inside {payload_dir}")
    if len(apps) > 1:
        raise ValueError(f"Multiple .app bundles found in {payload_dir}: {[a.name for a in apps]}")
    return apps[0]


def parse_info_plist(app_dir: Path) -> dict[str, Any]:
    """Parse standard identity keys from <App>.app/Info.plist."""
    plist_path = Path(app_dir) / "Info.plist"
    if not plist_path.is_file():
        raise FileNotFoundError(f"Info.plist not found at {plist_path}")

    with open(plist_path, "rb") as f:
        plist_data = plistlib.load(f)

    keys = (
        "CFBundleName",
        "CFBundleDisplayName",
        "CFBundleIdentifier",
        "CFBundleShortVersionString",
        "CFBundleVersion",
        "CFBundleExecutable",
        "MinimumOSVersion",
        "UIDeviceFamily",
        "DTPlatformName",
        "DTSDKName",
        "CFBundleSupportedPlatforms",
        "BuildMachineOSBuild",
        "UIRequiredDeviceCapabilities",
        "CADisableMinimumFrameDurationOnPhone",
        "UIApplicationSupportsIndirectInputEvents",
        "UISupportedInterfaceOrientations",
        "UISupportedInterfaceOrientations~ipad",
    )
    return {k: plist_data.get(k) for k in keys if k in plist_data}


def _sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def triage_app_bundle(app_dir: Path, source_ipa: Path | None = None) -> dict[str, Any]:
    """Inspect an unpacked <App>.app directory and return a structured triage report."""
    app_dir = Path(app_dir)
    info = parse_info_plist(app_dir)
    exec_name = info.get("CFBundleExecutable")
    if not exec_name:
        raise ValueError("Info.plist is missing CFBundleExecutable")

    exec_path = app_dir / exec_name
    if not exec_path.is_file():
        raise FileNotFoundError(f"Main executable not found: {exec_path}")

    main_macho = parse_macho_bytes(exec_path.read_bytes())

    frameworks: list[dict[str, Any]] = []
    fw_dir = app_dir / "Frameworks"
    if fw_dir.is_dir():
        for entry in sorted(fw_dir.iterdir()):
            bin_path: Path | None = None
            kind = "other"
            if entry.is_dir() and entry.name.endswith(".framework"):
                kind = "framework"
                stem = entry.name[:-10]
                candidate = entry / stem
                if candidate.is_file():
                    bin_path = candidate
            elif entry.is_file() and entry.name.endswith(".dylib"):
                kind = "dylib"
                bin_path = entry

            if bin_path is not None:
                try:
                    fw_macho = parse_macho_bytes(bin_path.read_bytes())
                    fw_slices = [
                        {
                            "arch": s["arch"],
                            "uuid": s["uuid"],
                            "cryptid": s["encryption"]["cryptid"] if s["encryption"] else None,
                            "is_encrypted": s["is_encrypted"],
                        }
                        for s in fw_macho["slices"]
                    ]
                    frameworks.append(
                        {
                            "name": entry.name,
                            "kind": kind,
                            "binary_relpath": str(bin_path.relative_to(app_dir)),
                            "slices": fw_slices,
                        }
                    )
                except MachOParseError as exc:
                    frameworks.append(
                        {
                            "name": entry.name,
                            "kind": kind,
                            "binary_relpath": str(bin_path.relative_to(app_dir)),
                            "error": str(exc),
                        }
                    )

    plugins: list[str] = []
    plugins_dir = app_dir / "PlugIns"
    if plugins_dir.is_dir():
        plugins = sorted(p.name for p in plugins_dir.iterdir() if p.is_dir() and p.name.endswith(".appex"))

    asset_counts: dict[str, int] = {ext: 0 for ext in NOTABLE_ASSET_EXTENSIONS}
    asset_samples: dict[str, list[str]] = {ext: [] for ext in NOTABLE_ASSET_EXTENSIONS}
    for item in app_dir.rglob("*"):
        if not item.is_file():
            continue
        suffix = item.suffix.lower()
        if suffix in asset_counts:
            asset_counts[suffix] += 1
            if len(asset_samples[suffix]) < 20:
                asset_samples[suffix].append(str(item.relative_to(app_dir)))

    nonzero_assets = {
        ext: {"count": count, "samples": asset_samples[ext]}
        for ext, count in asset_counts.items()
        if count > 0
    }

    storyboards = sorted(
        p.name for p in app_dir.iterdir() if p.is_dir() and p.name.endswith(".storyboardc")
    )
    nibs = sorted(
        p.name for p in app_dir.iterdir() if p.is_file() and p.name.endswith(".nib")
    )

    metallib_info: dict[str, Any] | None = None
    default_metallib = app_dir / "default.metallib"
    if default_metallib.is_file():
        try:
            metallib_info = parse_metallib_identifiers(default_metallib)
        except MachOParseError:
            metallib_info = None

    report: dict[str, Any] = {
        "source_ipa": str(source_ipa) if source_ipa else None,
        "source_ipa_sha256": _sha256_file(source_ipa) if source_ipa and source_ipa.is_file() else None,
        "app_dir": str(app_dir),
        "executable_relpath": exec_name,
        "executable_sha256": _sha256_file(exec_path),
        "info_plist": info,
        "main_macho": main_macho,
        "frameworks": frameworks,
        "plugins": plugins,
        "notable_assets": nonzero_assets,
        "storyboards": storyboards,
        "nibs": nibs,
        "metallib_shaders": metallib_info,
    }
    return report


def render_inventory_markdown(report: dict[str, Any]) -> str:
    """Render Obsidian-compatible Markdown for Alight Motion - IPA Inventory.md."""
    info = report.get("info_plist", {})
    slices = report.get("main_macho", {}).get("slices", [])
    primary = slices[0] if slices else {}

    bundle_id = info.get("CFBundleIdentifier", "UNKNOWN")
    short_ver = info.get("CFBundleShortVersionString", "UNKNOWN")
    build_ver = info.get("CFBundleVersion", "UNKNOWN")
    exec_name = info.get("CFBundleExecutable", "UNKNOWN")
    min_os = info.get("MinimumOSVersion", "UNKNOWN")
    device_family = info.get("UIDeviceFamily", "UNKNOWN")
    macho_uuid = primary.get("uuid") or "UNKNOWN"
    arch = primary.get("arch") or "UNKNOWN"
    enc = primary.get("encryption") or {}
    cryptid = enc.get("cryptid", "N/A")
    is_enc = primary.get("is_encrypted", False)

    lines = [
        "---",
        "title: Alight Motion - IPA Inventory",
        "tags:",
        "  - ios",
        "  - reverse-engineering",
        "  - ipa",
        "  - alight-motion",
        'vault: "C:\\\\Users\\\\jeduc\\\\Downloads\\\\Krypton\\\\K Mind\\\\Krypton"',
        "---",
        "",
        "# Alight Motion - IPA Inventory",
        "",
        "> [!info] Provenance",
        f"> - **Source IPA:** `{report.get('source_ipa') or 'unpacked .app'}`",
        f"> - **IPA SHA-256:** `{report.get('source_ipa_sha256') or 'N/A'}`",
        f"> - **Main Binary SHA-256:** `{report.get('executable_sha256', 'UNKNOWN')}`",
        "",
        "## Bundle & Binary Metadata",
        "",
        "| Field | Value |",
        "| :--- | :--- |",
        f"| `CFBundleIdentifier` | `{bundle_id}` |",
        f"| `CFBundleShortVersionString` | `{short_ver}` |",
        f"| `CFBundleVersion` | `{build_ver}` |",
        f"| `CFBundleExecutable` | `{exec_name}` |",
        f"| `MinimumOSVersion` | `{min_os}` |",
        f"| `UIDeviceFamily` | `{device_family}` |",
        f"| Primary Slice Arch | `{arch}` |",
        f"| Mach-O `LC_UUID` | `{macho_uuid}` |",
        f"| `cryptid` (FairPlay) | `{cryptid}` (`{'ENCRYPTED' if is_enc else 'DECRYPTED'}`) |",
        f"| ObjC Classes / Selectors | `{primary.get('objc', {}).get('class_count', 0)}` / `{primary.get('objc', {}).get('selector_count', 0)}` |",
        f"| ObjC `__objc_classlist` / Swift5 Types | `{primary.get('objc', {}).get('class_list_count', 0)}` / `{primary.get('swift', {}).get('type_descriptor_count', 0)}` |",
        f"| Storyboards (`.storyboardc`) / Nibs (`.nib`) | `{len(report.get('storyboards', []))}` / `{len(report.get('nibs', []))}` |",
        f"| `CADisableMinimumFrameDurationOnPhone` | `{info.get('CADisableMinimumFrameDurationOnPhone', 'ABSENT')}` |",
        f"| `UIApplicationSupportsIndirectInputEvents` | `{info.get('UIApplicationSupportsIndirectInputEvents', 'ABSENT')}` |",
        f"| `UISupportedInterfaceOrientations` | `{info.get('UISupportedInterfaceOrientations', 'ABSENT')}` |",
        f"| `UISupportedInterfaceOrientations~ipad` | `{info.get('UISupportedInterfaceOrientations~ipad', 'ABSENT')}` |",
        "",
        "## Linked Dynamic Libraries (Primary Slice)",
        "",
    ]

    dylibs = primary.get("dylibs", [])
    if dylibs:
        lines.extend(["| Command | Path | Current Version |", "| :--- | :--- | :--- |"])
        for dl in dylibs:
            lines.append(f"| `{dl['command']}` | `{dl['path']}` | `{dl['current_version']}` |")
    else:
        lines.append("_None recorded._")

    lines.extend(["", "## Embedded Frameworks & Dylibs", ""])
    frameworks = report.get("frameworks", [])
    if frameworks:
        lines.extend(["| Name | Kind | Arch | `cryptid` | UUID |", "| :--- | :--- | :--- | :--- | :--- |"])
        for fw in frameworks:
            if "error" in fw:
                lines.append(f"| `{fw['name']}` | `{fw['kind']}` | ERROR | - | `{fw['error']}` |")
            else:
                for sl in fw.get("slices", []):
                    lines.append(
                        f"| `{fw['name']}` | `{fw['kind']}` | `{sl['arch']}` | `{sl['cryptid']}` | `{sl['uuid']}` |"
                    )
    else:
        lines.append("_No embedded frameworks or dylibs found._")

    lines.extend(["", "## Entitlements (`LC_CODE_SIGNATURE`)", ""])
    ent_xml = primary.get("entitlements_xml")
    if ent_xml:
        lines.extend(["```xml", ent_xml.strip(), "```"])
    else:
        lines.append("_No embedded entitlements XML found._")

    lines.extend(["", "## Notable Engine & UI Assets", ""])
    assets = report.get("notable_assets", {})
    if assets:
        lines.extend(["| Extension | Count | Sample Paths |", "| :--- | :--- | :--- |"])
        for ext, info_a in assets.items():
            samples = ", ".join(f"`{s}`" for s in info_a["samples"][:5])
            lines.append(f"| `{ext}` | `{info_a['count']}` | {samples} |")
    else:
        lines.append("_No notable shader, UI, or model assets matched._")

    metallib = report.get("metallib_shaders")
    if metallib:
        lines.extend(
            [
                "",
                "## `default.metallib` Shader Summary",
                "",
                f"- **Size:** `{metallib['size']}` bytes | **Extracted Identifiers:** `{metallib['identifier_count']}` (full list in `work/symbols/metallib_shaders.txt`)",
            ]
        )

    lines.append("")
    return "\n".join(lines)


def _strip_large_symbol_lists_for_json(report: dict[str, Any]) -> dict[str, Any]:
    """Return a copy of the report with full raw ObjC/Swift/shader arrays replaced by counts + domain matches."""
    cloned = json.loads(json.dumps(report))
    for sl in cloned.get("main_macho", {}).get("slices", []):
        objc = sl.get("objc", {})
        objc.pop("classes", None)
        objc.pop("selectors", None)
        objc.pop("classdump", None)
        swift = sl.get("swift", {})
        swift.pop("types", None)
    if cloned.get("metallib_shaders"):
        cloned["metallib_shaders"].pop("identifiers", None)
    cloned.pop("storyboards", None)
    cloned.pop("nibs", None)
    return cloned


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Windows-native static triage for iOS .ipa archives and .app bundles."
    )
    parser.add_argument("target", type=Path, help="Path to an .ipa file or an unpacked .app directory")
    parser.add_argument(
        "--out",
        type=Path,
        default=Path("work/unpacked"),
        help="Destination directory for .ipa extraction (default: work/unpacked)",
    )
    parser.add_argument(
        "--report",
        type=Path,
        default=Path("work/triage_report.json"),
        help="Path to write JSON triage report (default: work/triage_report.json)",
    )
    parser.add_argument(
        "--dump-symbols-dir",
        type=Path,
        default=Path("work/symbols"),
        help="Directory to write objc_classes.txt and objc_selectors.txt (default: work/symbols)",
    )
    parser.add_argument(
        "--write-vault",
        type=Path,
        default=None,
        help="Optional path to write rendered Obsidian inventory Markdown (e.g. K Mind\\Krypton\\Alight Motion - IPA Inventory.md)",
    )
    args = parser.parse_args(argv)

    target: Path = args.target
    source_ipa: Path | None = None
    if target.is_file():
        source_ipa = target
        app_dir = safe_extract_ipa(target, args.out)
    elif target.is_dir():
        app_dir = target
    else:
        print(f"Error: target does not exist: {target}", file=sys.stderr)
        return 2

    report = triage_app_bundle(app_dir, source_ipa=source_ipa)

    args.report.parent.mkdir(parents=True, exist_ok=True)
    args.report.write_text(
        json.dumps(_strip_large_symbol_lists_for_json(report), indent=2), encoding="utf-8"
    )

    slices = report.get("main_macho", {}).get("slices", [])
    if slices and not slices[0].get("is_encrypted"):
        args.dump_symbols_dir.mkdir(parents=True, exist_ok=True)
        classes = slices[0]["objc"].get("classes", [])
        selectors = slices[0]["objc"].get("selectors", [])
        (args.dump_symbols_dir / "objc_classes.txt").write_text(
            "\n".join(classes) + ("\n" if classes else ""), encoding="utf-8"
        )
        (args.dump_symbols_dir / "objc_selectors.txt").write_text(
            "\n".join(selectors) + ("\n" if selectors else ""), encoding="utf-8"
        )

        classdump = slices[0]["objc"].get("classdump", [])
        cd_lines: list[str] = []
        for cls in classdump:
            cd_lines.append(f"CLASS {cls['name']} @ 0x{cls['class_vm']:x} ({cls['method_count']} methods)")
            for m in cls["methods"]:
                cd_lines.append(f"  {m['selector']} @ 0x{m['imp_vm']:x}")
        (args.dump_symbols_dir / "objc_classdump.txt").write_text(
            "\n".join(cd_lines) + ("\n" if cd_lines else ""), encoding="utf-8"
        )

        swift_types = slices[0].get("swift", {}).get("types", [])
        st_lines = [
            f"[{t['kind']}] {t['parent']}.{t['name']} @ file+0x{t['file_offset']:x} (vm=0x{(t['vm_addr'] or 0):x})"
            for t in swift_types
        ]
        (args.dump_symbols_dir / "swift_types.txt").write_text(
            "\n".join(st_lines) + ("\n" if st_lines else ""), encoding="utf-8"
        )

        sb_lines = ["[STORYBOARDS]"] + report.get("storyboards", []) + ["", "[NIBS]"] + report.get("nibs", [])
        (args.dump_symbols_dir / "storyboards_and_nibs.txt").write_text(
            "\n".join(sb_lines) + "\n", encoding="utf-8"
        )

        metallib = report.get("metallib_shaders")
        if metallib:
            (args.dump_symbols_dir / "metallib_shaders.txt").write_text(
                "\n".join(metallib.get("identifiers", [])) + "\n", encoding="utf-8"
            )

    if args.write_vault is not None:
        args.write_vault.parent.mkdir(parents=True, exist_ok=True)
        args.write_vault.write_text(render_inventory_markdown(report), encoding="utf-8")

    primary = slices[0] if slices else {}
    info = report["info_plist"]
    print(f"Bundle: {info.get('CFBundleIdentifier')} v{info.get('CFBundleShortVersionString')} ({info.get('CFBundleVersion')})")
    print(f"Primary slice: {primary.get('arch')} UUID={primary.get('uuid')} encrypted={primary.get('is_encrypted')}")
    print(f"Report written: {args.report}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
