# Mac Catalyst binary artifact

Microsoft's ONNX Runtime 1.24.2 Swift package ships iOS device, iOS Simulator,
and native macOS frameworks. Its source supports Mac Catalyst, but the published
binary XCFramework does not include a Catalyst slice. This fork adds that slice
without changing Microsoft's Objective-C wrapper.

## Local build

Prerequisites are Xcode, Python 3.10 or newer, CMake, Ninja, Git, and network
access. Run:

```sh
scripts/build-catalyst-artifact.sh
```

The first build clones and verifies the exact `microsoft/onnxruntime` v1.24.2
commit, then builds both Catalyst architectures. Intermediate output stays
under `.build/`; the final ZIP is written under `artifacts/`. Both directories
are ignored by Git.

When the local artifact exists, `Package.swift` selects it automatically. Set
`ORT_POD_LOCAL_PATH` to a package-relative archive path to override that choice,
matching the upstream package's existing behavior.

The build can reuse an existing ONNX Runtime checkout or already-built Catalyst
frameworks:

```sh
ORT_SOURCE_DIR=/path/to/onnxruntime \
ORT_ARM64_FRAMEWORK=/path/to/arm64/onnxruntime.framework \
ORT_X86_64_FRAMEWORK=/path/to/x86_64/onnxruntime.framework \
scripts/build-catalyst-artifact.sh
```

Both framework overrides must be supplied together. The build script verifies
the version and Microsoft's published archive checksum before assembly.
Set `ORT_PYTHON` if the desired Python 3.10+ executable is not on `PATH`.
Archive timestamps and extended attributes are normalized so reassembling the
same framework binaries produces the same SwiftPM checksum.

## Validation

The validator checks the XCFramework metadata, architectures, minimum OS
versions, and the `macabi` platform marker in both Catalyst binaries:

```sh
scripts/validate-catalyst-artifact.py artifacts/*.zip
```

## Release process

The GitHub Actions workflow is manual and only uploads a temporary workflow
artifact. It does not create a release, tag, commit, or repository change.

To publish a package release later:

1. Run the manual workflow and download its exact ZIP.
2. Put that ZIP in `artifacts/` and validate it locally.
3. Replace the checksum in `Package.swift` with the validator's SHA-256.
4. Commit and tag the package as `1.24.2-catalyst.1`.
5. Create a GitHub Release for that tag and upload the exact validated ZIP.

Consumers without a local artifact then download the release URL declared in
`Package.swift`. Do not rebuild the ZIP between computing its checksum and
uploading it.
