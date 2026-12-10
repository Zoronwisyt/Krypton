#!/usr/bin/env python3
"""Unit tests for tools/repack_ipa.py."""

from __future__ import annotations

import plistlib
import struct
import tempfile
import unittest
import zipfile
from pathlib import Path

from tools import ipa_triage, repack_ipa
from tools.test_ipa_triage import build_synthetic_macho64


class TestRepackIpa(unittest.TestCase):
    def test_inject_weak_dylib_idempotent_and_valid(self) -> None:
        raw = build_synthetic_macho64(
            dylibs=[("/System/Library/Frameworks/Metal.framework/Metal", (3, 1, 0))]
        ) + (b"\x00" * 128)
        # Ensure generous padding before first section
        parsed_before = ipa_triage.parse_macho_bytes(raw)
        self.assertEqual(len(parsed_before["slices"][0]["dylibs"]), 1)

        injected = repack_ipa.inject_weak_dylib_macho64(raw, "@rpath/KryptonOverhaul.dylib")
        parsed_after = ipa_triage.parse_macho_bytes(injected)
        dylibs = parsed_after["slices"][0]["dylibs"]
        self.assertEqual(len(dylibs), 2)
        self.assertEqual(dylibs[1]["command"], "LC_LOAD_WEAK_DYLIB")
        self.assertEqual(dylibs[1]["path"], "@rpath/KryptonOverhaul.dylib")

        # Second injection must be a no-op
        injected_twice = repack_ipa.inject_weak_dylib_macho64(injected, "@rpath/KryptonOverhaul.dylib")
        self.assertEqual(injected, injected_twice)

    def test_inject_weak_dylib_rejects_insufficient_padding(self) -> None:
        # Build Mach-O and force first section offset right at header end
        raw = bytearray(build_synthetic_macho64(objc_classes=["AMTest"]))
        sizeofcmds = struct.unpack_from("<I", raw, 20)[0]
        hdr_end = 32 + sizeofcmds
        # Patch first section offset (at LC_SEGMENT_64 + 72 + 48 = 32 + 72 + 48 = 152) to hdr_end
        struct.pack_into("<I", raw, 32 + 72 + 48, hdr_end)
        with self.assertRaises(repack_ipa.MachOInjectError):
            repack_ipa.inject_weak_dylib_macho64(bytes(raw), "@rpath/KryptonOverhaul.dylib")

    def test_end_to_end_repack_app_to_ipa(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            app_dir = tmp_path / "Payload" / "AlightTest.app"
            app_dir.mkdir(parents=True)
            (app_dir / "_CodeSignature").mkdir()
            (app_dir / "_CodeSignature" / "CodeResources").write_text("stale", encoding="utf-8")
            (app_dir / "cyan.entitlements").write_text("stale", encoding="utf-8")

            main_bin = build_synthetic_macho64(
                slice_uuid="11111111-2222-3333-4444-555555555555",
                dylibs=[("/System/Library/Frameworks/UIKit.framework/UIKit", (1, 0, 0))],
            ) + (b"\x00" * 128)
            (app_dir / "AlightTest").write_bytes(main_bin)

            with open(app_dir / "Info.plist", "wb") as f:
                plistlib.dump(
                    {
                        "CFBundleIdentifier": "com.alightcreative.motion",
                        "CFBundleDisplayName": "Alight Motion",
                        "CFBundleExecutable": "AlightTest",
                        "CFBundleShortVersionString": "6.2.60",
                        "CFBundleVersion": "869",
                        "CFBundleURLTypes": [
                            {"CFBundleURLSchemes": ["com.alightcreative.motion", "alightmotion"]}
                        ],
                    },
                    f,
                )

            dylib_file = tmp_path / "KryptonOverhaul.dylib"
            dylib_file.write_bytes(build_synthetic_macho64(slice_uuid="AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"))

            out_ipa = tmp_path / "out" / "Krypton.ipa"
            res = repack_ipa.repack_app_to_ipa(
                source_app_dir=app_dir,
                dylib_path=dylib_file,
                output_ipa=out_ipa,
                bundle_id="com.krypton.alightmotion",
                display_name="Krypton Motion",
            )
            self.assertTrue(out_ipa.is_file())
            self.assertEqual(res["bundle_id"], "com.krypton.alightmotion")

            # Verify POSIX +x permissions in zip and stale signatures removed
            with zipfile.ZipFile(out_ipa, "r") as zf:
                names = zf.namelist()
                self.assertNotIn("Payload/AlightTest.app/_CodeSignature/CodeResources", names)
                self.assertNotIn("Payload/AlightTest.app/cyan.entitlements", names)
                exec_info = zf.getinfo("Payload/AlightTest.app/AlightTest")
                dylib_info = zf.getinfo("Payload/AlightTest.app/Frameworks/KryptonOverhaul.dylib")
                self.assertEqual((exec_info.external_attr >> 16) & 0o777, 0o755)
                self.assertEqual((dylib_info.external_attr >> 16) & 0o777, 0o755)

            # Verify via ipa_triage end-to-end
            extracted_app = ipa_triage.safe_extract_ipa(out_ipa, tmp_path / "verify")
            report = ipa_triage.triage_app_bundle(extracted_app, source_ipa=out_ipa)
            self.assertEqual(report["info_plist"]["CFBundleIdentifier"], "com.krypton.alightmotion")
            self.assertTrue(report["info_plist"]["CADisableMinimumFrameDurationOnPhone"])
            self.assertTrue(report["info_plist"]["UIApplicationSupportsIndirectInputEvents"])
            dylib_paths = [d["path"] for d in report["main_macho"]["slices"][0]["dylibs"]]
            self.assertIn("@rpath/KryptonOverhaul.dylib", dylib_paths)
            fw_names = [fw["name"] for fw in report["frameworks"]]
            self.assertIn("KryptonOverhaul.dylib", fw_names)


if __name__ == "__main__":
    unittest.main()
