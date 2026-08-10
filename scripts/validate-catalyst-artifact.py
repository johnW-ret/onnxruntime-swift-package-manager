#!/usr/bin/env python3

import hashlib
import os
import plistlib
import subprocess
import sys
import tempfile
from pathlib import Path


EXPECTED_SLICES = {
    "ios-arm64": ("ios", None, {"arm64"}, "15.0"),
    "ios-arm64_x86_64-simulator": (
        "ios",
        "simulator",
        {"arm64", "x86_64"},
        "15.0",
    ),
    "ios-arm64_x86_64-maccatalyst": (
        "ios",
        "maccatalyst",
        {"arm64", "x86_64"},
        "14.0",
    ),
    "macos-arm64_x86_64": ("macos", None, {"arm64", "x86_64"}, "14.0"),
}


def run(*arguments: str) -> str:
    return subprocess.run(arguments, check=True, text=True, capture_output=True).stdout


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def fail(message: str) -> None:
    raise RuntimeError(message)


def validate(archive: Path) -> None:
    if not archive.is_file():
        fail(f"archive not found: {archive}")

    with tempfile.TemporaryDirectory(prefix="onnxruntime-catalyst-validation-") as temp:
        root = Path(temp)
        subprocess.run(["/usr/bin/ditto", "-x", "-k", archive, root], check=True)
        frameworks = list(root.glob("**/onnxruntime.xcframework"))
        if len(frameworks) != 1:
            fail(f"expected one XCFramework, found {len(frameworks)}")
        xcframework = frameworks[0]

        with (xcframework / "Info.plist").open("rb") as stream:
            metadata = plistlib.load(stream)
        libraries = {
            library["LibraryIdentifier"]: library
            for library in metadata["AvailableLibraries"]
        }
        if set(libraries) != set(EXPECTED_SLICES):
            fail(
                "unexpected slices:\n"
                f"expected {sorted(EXPECTED_SLICES)}\n"
                f"actual   {sorted(libraries)}"
            )

        for identifier, expected in EXPECTED_SLICES.items():
            platform, variant, architectures, minimum_os = expected
            library = libraries[identifier]
            if library["SupportedPlatform"] != platform:
                fail(f"{identifier}: incorrect platform")
            if library.get("SupportedPlatformVariant") != variant:
                fail(f"{identifier}: incorrect platform variant")
            if set(library["SupportedArchitectures"]) != architectures:
                fail(f"{identifier}: incorrect metadata architectures")

            framework = xcframework / identifier / library["LibraryPath"]
            binary = framework / framework.stem
            actual_architectures = set(run("/usr/bin/lipo", "-archs", binary).split())
            if actual_architectures != architectures:
                fail(f"{identifier}: incorrect binary architectures")

            plist_candidates = (
                framework / "Info.plist",
                framework / "Resources" / "Info.plist",
                framework / "Versions" / "A" / "Resources" / "Info.plist",
            )
            framework_plist = next(
                (candidate for candidate in plist_candidates if candidate.is_file()),
                None,
            )
            if framework_plist is None:
                fail(f"{identifier}: Info.plist not found")
            with framework_plist.open("rb") as stream:
                framework_metadata = plistlib.load(stream)
            if framework_metadata.get("MinimumOSVersion") != minimum_os:
                fail(f"{identifier}: incorrect MinimumOSVersion")

            if variant == "maccatalyst":
                load_commands = run("/usr/bin/otool", "-l", binary)
                if load_commands.count("platform 6") != len(architectures):
                    fail(f"{identifier}: binary is not built for Mac Catalyst")

            print(f"verified {identifier}: {', '.join(sorted(architectures))}")

    print(f"sha256 {sha256(archive)}")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        print(f"usage: {Path(sys.argv[0]).name} <artifact.zip>", file=sys.stderr)
        sys.exit(2)
    try:
        validate(Path(os.path.abspath(sys.argv[1])))
    except (KeyError, OSError, RuntimeError, subprocess.CalledProcessError) as error:
        print(f"error: {error}", file=sys.stderr)
        sys.exit(1)
