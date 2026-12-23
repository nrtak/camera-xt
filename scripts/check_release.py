"""Check Pixda's permissions and manifest in source or an exported iPhone app."""
from pathlib import Path
import argparse
import plistlib
import re
import zipfile


def check(info, manifest):
    for key in ("NSCameraUsageDescription", "NSPhotoLibraryAddUsageDescription"):
        if not all(term in info.get(key, "").lower() for term in ("photo", "video")):
            raise ValueError(f"{key} must explain photos and video")
    for key in ("NSMicrophoneUsageDescription", "NSMotionUsageDescription"):
        if not info.get(key, "").strip():
            raise ValueError(f"Missing {key}")
    if "NSPhotoLibraryUsageDescription" in info:
        raise ValueError("Review the privacy policy before adding full library access")
    if manifest.get("NSPrivacyTracking") is not False or manifest.get("NSPrivacyCollectedDataTypes") != []:
        raise ValueError("Review tracking and data disclosures before release")
    reasons = {row["NSPrivacyAccessedAPIType"]: row["NSPrivacyAccessedAPITypeReasons"]
               for row in manifest["NSPrivacyAccessedAPITypes"]}
    for suffix, code in (("SystemBootTime", "35F9.1"), ("UserDefaults", "CA92.1"), ("DiskSpace", "E174.1"),
                         ("DiskSpace", "85F4.1")):
        if code not in reasons.get("NSPrivacyAccessedAPICategory" + suffix, []):
            raise ValueError(f"Missing privacy reason {suffix} {code}")


def check_export(path, bundle):
    with zipfile.ZipFile(path) as archive:
        roots = [name[:-len("Info.plist")] for name in archive.namelist()
                 if re.fullmatch(r"Payload/[^/]+[.]app/Info[.]plist", name)]
        if len(roots) != 1:
            raise ValueError("Expected one exported application")
        root = roots[0]
        info = plistlib.loads(archive.read(root + "Info.plist"))
        if info["CFBundleIdentifier"] != bundle:
            raise ValueError("Unexpected application identifier")
        if not re.fullmatch(r"[0-9]+(?:[.][0-9]+){1,2}", info["CFBundleShortVersionString"]):
            raise ValueError("Expected a resolved marketing version")
        if not re.fullmatch(r"[0-9]+(?:[.][0-9]+){0,2}", info["CFBundleVersion"]):
            raise ValueError("Expected a numeric build number")
        check(info, plistlib.loads(archive.read(root + "PrivacyInfo.xcprivacy")))
        print("Verified exported version", info["CFBundleShortVersionString"], "build", info["CFBundleVersion"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--export", type=Path)
    parser.add_argument("--bundle", default="com.cameraxt.app")
    args = parser.parse_args()
    if args.export:
        from upload_testflight import exported_ipa
        check_export(exported_ipa(args.export), args.bundle)
    else:
        root = Path(__file__).resolve().parents[1] / "LocalCamera"
        check(plistlib.loads((root / "Info.plist").read_bytes()),
              plistlib.loads((root / "PrivacyInfo.xcprivacy").read_bytes()))
        print("Verified source permission prompts and privacy reasons")
