#!/usr/bin/env python3
"""Unit tests for tools/ipa_triage.py using synthetic Mach-O and IPA fixtures."""

from __future__ import annotations

import plistlib
import struct
import tempfile
import unittest
import uuid
import zipfile
from pathlib import Path

from tools import ipa_triage


def _pad16(name: str) -> bytes:
    raw = name.encode("utf-8")[:16]
    return raw + b"\x00" * (16 - len(raw))


def _align8(buf: bytes) -> bytes:
    rem = len(buf) % 8
    return buf if rem == 0 else buf + b"\x00" * (8 - rem)


def _pack_version(major: int, minor: int, patch: int) -> int:
    return ((major & 0xFFFF) << 16) | ((minor & 0xFF) << 8) | (patch & 0xFF)


def _build_dylib_cmd(cmd_id: int, path: str, cur_ver: tuple[int, int, int]) -> bytes:
    path_bytes = path.encode("utf-8") + b"\x00"
    body = struct.pack("<IIII", 24, 0, _pack_version(*cur_ver), _pack_version(1, 0, 0)) + path_bytes
    cmd_bytes = struct.pack("<II", cmd_id, 8 + len(body)) + body
    return _align8(cmd_bytes)


def _fix_cmdsize(cmd_bytes: bytes) -> bytes:
    aligned = _align8(cmd_bytes)
    cmd_id = struct.unpack_from("<I", aligned, 0)[0]
    return struct.pack("<II", cmd_id, len(aligned)) + aligned[8:]


def _build_rpath_cmd(path: str) -> bytes:
    path_bytes = path.encode("utf-8") + b"\x00"
    raw = struct.pack("<III", ipa_triage.LC_RPATH, 0, 12) + path_bytes
    return _fix_cmdsize(raw)


def _build_superblob(entitlements_xml: str) -> bytes:
    ent_bytes = entitlements_xml.encode("utf-8")
    ent_blob = struct.pack(">II", ipa_triage.CSMAGIC_EMBEDDED_ENTITLEMENTS, 8 + len(ent_bytes)) + ent_bytes
    header_size = 12 + 8  # SuperBlob header + 1 BlobIndex
    total_len = header_size + len(ent_blob)
    super_hdr = struct.pack(">III", ipa_triage.CSMAGIC_EMBEDDED_SIGNATURE, total_len, 1)
    idx = struct.pack(">II", 5, header_size)
    return super_hdr + idx + ent_blob


def build_synthetic_macho64(
    *,
    cputype: int = ipa_triage.CPU_TYPE_ARM64,
    cpusubtype: int = 0,
    slice_uuid: str = "11223344-5566-7788-99AA-BBCCDDEEFF00",
    cryptid: int = 0,
    dylibs: list[tuple[str, tuple[int, int, int]]] | None = None,
    rpaths: list[str] | None = None,
    objc_classes: list[str] | None = None,
    objc_selectors: list[str] | None = None,
    swift5_type_count: int = 0,
    entitlements_xml: str | None = None,
) -> bytes:
    dylibs = dylibs or []
    rpaths = rpaths or []
    objc_classes = objc_classes or []
    objc_selectors = objc_selectors or []

    # Prepare section payloads
    cls_payload = b"\x00".join(c.encode("utf-8") for c in objc_classes) + (b"\x00" if objc_classes else b"")
    sel_payload = b"\x00".join(s.encode("utf-8") for s in objc_selectors) + (b"\x00" if objc_selectors else b"")
    swift_payload = b"\x00" * (swift5_type_count * 4)
    sig_payload = _build_superblob(entitlements_xml) if entitlements_xml else b""

    # Count commands to compute header + commands size
    sections_meta = []
    if cls_payload:
        sections_meta.append(("__TEXT", "__objc_classname", cls_payload))
    if sel_payload:
        sections_meta.append(("__TEXT", "__objc_methname", sel_payload))
    if swift_payload:
        sections_meta.append(("__TEXT", "__swift5_types", swift_payload))

    cmds_pre: list[bytes] = []
    cmds_pre.append(struct.pack("<II", ipa_triage.LC_UUID, 24) + uuid.UUID(slice_uuid).bytes)
    cmds_pre.append(
        struct.pack("<IIIIII", ipa_triage.LC_BUILD_VERSION, 24, 2, _pack_version(15, 0, 0), _pack_version(17, 4, 0), 0)
    )
    cmds_pre.append(struct.pack("<IIIIII", ipa_triage.LC_ENCRYPTION_INFO_64, 24, 0x4000, 0x1000, cryptid, 0))
    for path, ver in dylibs:
        cmds_pre.append(_fix_cmdsize(_build_dylib_cmd(ipa_triage.LC_LOAD_DYLIB, path, ver)))
    for rp in rpaths:
        cmds_pre.append(_build_rpath_cmd(rp))

    seg_cmdsize = 72 + len(sections_meta) * 80
    sig_cmdsize = 16 if sig_payload else 0
    sizeofcmds = sum(len(c) for c in cmds_pre) + seg_cmdsize + sig_cmdsize
    ncmds = len(cmds_pre) + 1 + (1 if sig_payload else 0)

    payload_cursor = 32 + sizeofcmds
    # Align payload start to 16 bytes
    if payload_cursor % 16 != 0:
        payload_cursor += 16 - (payload_cursor % 16)

    sec_records = []
    sec_blobs = bytearray()
    sec_blobs.extend(b"\x00" * (payload_cursor - (32 + sizeofcmds)))
    cur_off = payload_cursor
    for segname, sectname, blob in sections_meta:
        sec_records.append((sectname, segname, 0x100000000 + cur_off, len(blob), cur_off))
        sec_blobs.extend(blob)
        cur_off += len(blob)

    seg_cmd = bytearray(
        struct.pack(
            "<II16sQQQQIIII",
            ipa_triage.LC_SEGMENT_64,
            seg_cmdsize,
            _pad16("__TEXT"),
            0x100000000,
            max(0x1000, cur_off),
            0,
            cur_off,
            5,
            5,
            len(sec_records),
            0,
        )
    )
    for sectname, segname, s_addr, s_size, s_off in sec_records:
        seg_cmd.extend(
            struct.pack(
                "<16s16sQQIIIIIIII",
                _pad16(sectname),
                _pad16(segname),
                s_addr,
                s_size,
                s_off,
                2,
                0,
                0,
                0,
                0,
                0,
                0,
            )
        )

    cmds_final = [bytes(seg_cmd)] + cmds_pre
    if sig_payload:
        sig_off = cur_off
        cmds_final.append(struct.pack("<IIII", ipa_triage.LC_CODE_SIGNATURE, 16, sig_off, len(sig_payload)))
        sec_blobs.extend(sig_payload)

    header = struct.pack(
        "<IIIIIIII",
        ipa_triage.MH_MAGIC_64,
        cputype,
        cpusubtype,
        2,  # MH_EXECUTE
        ncmds,
        sizeofcmds,
        0,
        0,
    )
    return header + b"".join(cmds_final) + bytes(sec_blobs)


def build_fat_macho(slices: list[tuple[int, int, bytes]]) -> bytes:
    header_size = 8 + len(slices) * 20
    offset = header_size
    if offset % 16 != 0:
        offset += 16 - (offset % 16)

    arch_entries = bytearray()
    body = bytearray(b"\x00" * (offset - header_size))
    for cputype, cpusubtype, slice_bytes in slices:
        arch_entries.extend(struct.pack(">IIIII", cputype, cpusubtype, offset, len(slice_bytes), 4))
        body.extend(slice_bytes)
        offset += len(slice_bytes)

    fat_hdr = struct.pack(">II", ipa_triage.FAT_MAGIC, len(slices))
    return fat_hdr + bytes(arch_entries) + bytes(body)


class TestIpaTriage(unittest.TestCase):
    def test_parse_thin_macho64_decrypted(self) -> None:
        ent_xml = '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>application-identifier</key><string>ABC.com.example.app</string></dict></plist>'
        raw = build_synthetic_macho64(
            slice_uuid="AABBCCDD-1122-3344-5566-778899AABBCC",
            cryptid=0,
            dylibs=[
                ("/System/Library/Frameworks/UIKit.framework/UIKit", (1, 2, 3)),
                ("/System/Library/Frameworks/Metal.framework/Metal", (2, 0, 1)),
            ],
            rpaths=["@executable_path/Frameworks"],
            objc_classes=["AMTimelineViewController", "AMMetalRenderEngine", "HelperClass"],
            objc_selectors=["renderFrame:", "addKeyframe:"],
            swift5_type_count=5,
            entitlements_xml=ent_xml,
        )

        parsed = ipa_triage.parse_macho_bytes(raw)
        self.assertFalse(parsed["is_fat"])
        self.assertEqual(parsed["slice_count"], 1)
        sl = parsed["slices"][0]
        self.assertEqual(sl["arch"], "arm64")
        self.assertEqual(sl["filetype"], "MH_EXECUTE")
        self.assertEqual(sl["uuid"], "AABBCCDD-1122-3344-5566-778899AABBCC")
        self.assertFalse(sl["is_encrypted"])
        self.assertEqual(sl["encryption"]["cryptid"], 0)
        self.assertEqual(sl["build_versions"][0]["platform"], "iOS")
        self.assertEqual(sl["build_versions"][0]["minos"], "15.0.0")
        self.assertEqual(len(sl["dylibs"]), 2)
        self.assertEqual(sl["dylibs"][1]["current_version"], "2.0.1")
        self.assertEqual(sl["rpaths"], ["@executable_path/Frameworks"])
        self.assertEqual(sl["objc"]["class_count"], 3)
        self.assertEqual(sl["objc"]["selector_count"], 2)
        self.assertIn("Timeline", sl["objc"]["domain_classes"])
        self.assertIn("Metal", sl["objc"]["domain_classes"])
        self.assertEqual(sl["swift"]["type_descriptor_count"], 5)
        self.assertIn("application-identifier", sl["entitlements_xml"])

    def test_parse_encrypted_macho_skips_objc(self) -> None:
        raw = build_synthetic_macho64(
            cryptid=1,
            objc_classes=["EncryptedGarbageName"],
            objc_selectors=["badSelector:"],
        )
        parsed = ipa_triage.parse_macho_bytes(raw)
        sl = parsed["slices"][0]
        self.assertTrue(sl["is_encrypted"])
        self.assertTrue(sl["objc"]["skipped_encrypted"])
        self.assertEqual(sl["objc"]["class_count"], 0)
        self.assertEqual(sl["objc"]["classes"], [])
        self.assertTrue(sl["swift"]["skipped_encrypted"])

    def test_parse_fat_macho_multiple_slices(self) -> None:
        arm64_slice = build_synthetic_macho64(
            cputype=ipa_triage.CPU_TYPE_ARM64,
            slice_uuid="11111111-1111-1111-1111-111111111111",
        )
        x64_slice = build_synthetic_macho64(
            cputype=ipa_triage.CPU_TYPE_X86_64,
            slice_uuid="22222222-2222-2222-2222-222222222222",
        )
        fat = build_fat_macho(
            [
                (ipa_triage.CPU_TYPE_ARM64, 0, arm64_slice),
                (ipa_triage.CPU_TYPE_X86_64, 0, x64_slice),
            ]
        )
        parsed = ipa_triage.parse_macho_bytes(fat)
        self.assertTrue(parsed["is_fat"])
        self.assertEqual(parsed["slice_count"], 2)
        self.assertEqual([s["arch"] for s in parsed["slices"]], ["arm64", "x86_64"])
        self.assertEqual(parsed["slices"][0]["uuid"], "11111111-1111-1111-1111-111111111111")
        self.assertEqual(parsed["slices"][1]["uuid"], "22222222-2222-2222-2222-222222222222")

    def test_truncated_or_corrupted_macho_raises(self) -> None:
        valid = build_synthetic_macho64()
        # Truncated header
        with self.assertRaises(ipa_triage.MachOParseError):
            ipa_triage.parse_macho_bytes(valid[:16])

        # Load commands overflowing file
        corrupted = bytearray(valid)
        struct.pack_into("<I", corrupted, 20, 0xFFFFFF)  # huge sizeofcmds
        with self.assertRaises(ipa_triage.MachOParseError):
            ipa_triage.parse_macho_bytes(bytes(corrupted))

        # Invalid cmdsize < 8
        bad_cmdsize = bytearray(valid)
        struct.pack_into("<I", bad_cmdsize, 36, 4)
        with self.assertRaises(ipa_triage.MachOParseError):
            ipa_triage.parse_macho_bytes(bytes(bad_cmdsize))

    def test_safe_extract_ipa_blocks_zip_slip(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            malicious_ipa = tmp_path / "evil.ipa"
            dest = tmp_path / "out"
            with zipfile.ZipFile(malicious_ipa, "w") as zf:
                zf.writestr("../../escaped.txt", "pwned")

            with self.assertRaises(ValueError):
                ipa_triage.safe_extract_ipa(malicious_ipa, dest)
            self.assertFalse((tmp_path / "escaped.txt").exists())

    def test_end_to_end_synthetic_ipa_triage(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            ipa_path = tmp_path / "AlightTest.ipa"
            extract_dir = tmp_path / "unpacked"

            main_bin = build_synthetic_macho64(
                slice_uuid="DEADBEEF-CAFE-BABE-1234-567890ABCDEF",
                dylibs=[("/System/Library/Frameworks/Metal.framework/Metal", (3, 1, 0))],
                objc_classes=["AMLayerNode", "AMEffectStack"],
                objc_selectors=["applyEffect:"],
                entitlements_xml="<plist><dict><key>get-task-allow</key><true/></dict></plist>",
            )
            fw_bin = build_synthetic_macho64(
                slice_uuid="99999999-8888-7777-6666-555555555555",
                cryptid=0,
            )
            plist_bytes = plistlib.dumps(
                {
                    "CFBundleIdentifier": "com.example.alighttest",
                    "CFBundleShortVersionString": "5.0.0",
                    "CFBundleVersion": "12345",
                    "CFBundleExecutable": "AlightTest",
                    "MinimumOSVersion": "15.0",
                    "UIDeviceFamily": [1, 2],
                }
            )

            with zipfile.ZipFile(ipa_path, "w") as zf:
                zf.writestr("Payload/AlightTest.app/Info.plist", plist_bytes)
                zf.writestr("Payload/AlightTest.app/AlightTest", main_bin)
                zf.writestr("Payload/AlightTest.app/Frameworks/RenderCore.framework/RenderCore", fw_bin)
                zf.writestr("Payload/AlightTest.app/shaders/default.metallib", b"MTLB")

            app_dir = ipa_triage.safe_extract_ipa(ipa_path, extract_dir)
            report = ipa_triage.triage_app_bundle(app_dir, source_ipa=ipa_path)
            md = ipa_triage.render_inventory_markdown(report)

            self.assertEqual(report["info_plist"]["CFBundleIdentifier"], "com.example.alighttest")
            self.assertEqual(report["frameworks"][0]["name"], "RenderCore.framework")
            self.assertIn(".metallib", report["notable_assets"])
            self.assertIn("DEADBEEF-CAFE-BABE-1234-567890ABCDEF", md)
            self.assertIn("com.example.alighttest", md)
            self.assertIn("RenderCore.framework", md)

    def test_parse_swift5_types(self) -> None:
        buf = bytearray(0x400)
        # Module descriptor at 0x100: flags=0 (Module), parent=0, name_rel -> "AlightMotion" at 0x120
        mod_off = 0x100
        mod_name_off = 0x120
        buf[mod_name_off : mod_name_off + 13] = b"AlightMotion\x00"
        struct.pack_into("<Iii", buf, mod_off, 0, 0, mod_name_off - (mod_off + 8))

        # Class descriptor at 0x140: flags=16 (class), parent -> mod_off, name -> "AMCompositor" at 0x160
        cls_off = 0x140
        cls_name_off = 0x160
        buf[cls_name_off : cls_name_off + 13] = b"AMCompositor\x00"
        struct.pack_into("<Iii", buf, cls_off, 16, mod_off - (cls_off + 4), cls_name_off - (cls_off + 8))

        # __TEXT,__swift5_types at 0x200 (1 entry pointing to cls_off)
        sec_off = 0x200
        struct.pack_into("<i", buf, sec_off, cls_off - sec_off)

        segments = [
            {
                "segname": "__TEXT",
                "vmaddr": 0x100000000,
                "vmsize": 0x1000,
                "fileoff": 0,
                "filesize": len(buf),
                "sections": [
                    {
                        "segname": "__TEXT",
                        "sectname": "__swift5_types",
                        "addr": 0x100000000 + sec_off,
                        "size": 4,
                        "offset": sec_off,
                    }
                ],
            }
        ]
        types = ipa_triage.parse_swift5_types(bytes(buf), segments)
        self.assertEqual(len(types), 1)
        self.assertEqual(types[0]["kind"], "class")
        self.assertEqual(types[0]["parent"], "AlightMotion")
        self.assertEqual(types[0]["name"], "AMCompositor")
        self.assertEqual(types[0]["file_offset"], cls_off)
        self.assertEqual(types[0]["vm_addr"], 0x100000000 + cls_off)

    def test_parse_objc_classlist_chained_relative_methods(self) -> None:
        buf = bytearray(0x600)
        text_vm = 0x100000000
        data_vm = 0x100000300

        # Strings in __TEXT
        cls_name_off = 0x100
        buf[cls_name_off : cls_name_off + 13] = b"TimelineView\x00"
        sel_name_off = 0x120
        buf[sel_name_off : sel_name_off + 12] = b"reloadData\x00\x00"
        imp_off = 0x140  # synthetic IMP target

        # Relative method list at 0x200 (1 entry, entsize = 12 | 0x80000000 | 0x40000000 direct sel)
        meth_off = 0x200
        meth_vm = text_vm + meth_off
        struct.pack_into("<II", buf, meth_off, 0xC000000C, 1)
        entry_vm = meth_vm + 8
        struct.pack_into(
            "<iii",
            buf,
            meth_off + 8,
            (text_vm + sel_name_off) - entry_vm,
            0,
            (text_vm + imp_off) - (entry_vm + 8),
        )

        # class_ro_t at 0x300 (__DATA_CONST)
        ro_off = 0x300
        ro_vm = text_vm + ro_off
        struct.pack_into("<QQ", buf, ro_off + 24, 0x0010000000000000 | (text_vm + cls_name_off), 0x0010000000000000 | meth_vm)

        # objc_class at 0x360 (__DATA_CONST)
        cls_off = 0x360
        cls_vm = text_vm + cls_off
        struct.pack_into("<Q", buf, cls_off + 32, 0x0010000000000000 | ro_vm)

        # __objc_classlist at 0x3A0
        clslist_off = 0x3A0
        struct.pack_into("<Q", buf, clslist_off, 0x0010000000000000 | cls_vm)

        segments = [
            {
                "segname": "__TEXT",
                "vmaddr": text_vm,
                "vmsize": 0x300,
                "fileoff": 0,
                "filesize": 0x300,
                "sections": [],
            },
            {
                "segname": "__DATA_CONST",
                "vmaddr": data_vm,
                "vmsize": 0x300,
                "fileoff": 0x300,
                "filesize": 0x300,
                "sections": [
                    {
                        "segname": "__DATA_CONST",
                        "sectname": "__objc_classlist",
                        "addr": text_vm + clslist_off,
                        "size": 8,
                        "offset": clslist_off,
                    }
                ],
            },
        ]
        classes = ipa_triage.parse_objc_classlist(bytes(buf), segments, is_64=True)
        self.assertEqual(len(classes), 1)
        self.assertEqual(classes[0]["name"], "TimelineView")
        self.assertEqual(classes[0]["method_count"], 1)
        self.assertEqual(classes[0]["methods"][0]["selector"], "reloadData")
        self.assertEqual(classes[0]["methods"][0]["imp_vm"], text_vm + imp_off)


if __name__ == "__main__":
    unittest.main()
