import plistlib
from pathlib import Path
import tempfile
import unittest
import zipfile

from check_release import check_export


class ReleaseArchiveTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.ipa = Path(directory.name) / "test.ipa"
        source = Path(__file__).resolve().parents[1] / "LocalCamera"
        self.info = plistlib.loads((source / "Info.plist").read_bytes())
        self.info["CFBundleIdentifier"] = "com.cameraxt.app"
        self.info["CFBundleShortVersionString"] = "1.0"
        self.info["CFBundleVersion"] = "1"
        self.manifest = plistlib.loads((source / "PrivacyInfo.xcprivacy").read_bytes())

    def package(self, prefix="Payload/Pixda.app/"):
        with zipfile.ZipFile(self.ipa, "w") as archive:
            archive.writestr("Payload/Pixda.app/Info.plist", plistlib.dumps(self.info, fmt=plistlib.FMT_BINARY))
            archive.writestr(prefix + "PrivacyInfo.xcprivacy", plistlib.dumps(self.manifest))

    def test_exported_manifest(self):
        self.package()
        check_export(self.ipa, "com.cameraxt.app")

    def test_sdk_manifest_cannot_replace_the_app_manifest(self):
        self.package("Payload/Pixda.app/Frameworks/Example.framework/")
        with self.assertRaises(KeyError):
            check_export(self.ipa, "com.cameraxt.app")

    def test_missing_recording_time_display_reason(self):
        disk = next(row for row in self.manifest["NSPrivacyAccessedAPITypes"]
                    if row["NSPrivacyAccessedAPIType"].endswith("DiskSpace"))
        disk["NSPrivacyAccessedAPITypeReasons"] = ["E174.1"]
        self.package()
        with self.assertRaisesRegex(ValueError, "85F4.1"):
            check_export(self.ipa, "com.cameraxt.app")

    def test_missing_elapsed_time_reason(self):
        entries = self.manifest["NSPrivacyAccessedAPITypes"]
        entries[:] = [row for row in entries if not row["NSPrivacyAccessedAPIType"].endswith("SystemBootTime")]
        self.package()
        with self.assertRaisesRegex(ValueError, "35F9.1"):
            check_export(self.ipa, "com.cameraxt.app")

    def test_photo_only_permission(self):
        self.info["NSCameraUsageDescription"] = "Take photos."
        self.package()
        with self.assertRaisesRegex(ValueError, "NSCameraUsageDescription"):
            check_export(self.ipa, "com.cameraxt.app")

    def test_placeholder_version(self):
        self.info["CFBundleShortVersionString"] = "$(MARKETING_VERSION)"
        self.package()
        with self.assertRaisesRegex(ValueError, "marketing version"):
            check_export(self.ipa, "com.cameraxt.app")

    def test_unexpected_app_record(self):
        self.package()
        with self.assertRaisesRegex(ValueError, "identifier"):
            check_export(self.ipa, "different.app")
