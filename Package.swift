// swift-tools-version: 5.9

// Copyright (c) Microsoft Corporation. All rights reserved.
// Licensed under the MIT License.
//
// A user of the Swift Package Manager (SPM) package will consume this file directly from the ORT SPM github repository.
// For example, the end user's config will look something like:
//
//     dependencies: [
//       .package(url: "https://github.com/microsoft/onnxruntime-swift-package-manager", from: "1.16.0"),
//       ...
//     ],
//
// NOTE: For valid version numbers, please refer to this page:
// https://github.com/microsoft/onnxruntime-swift-package-manager/releases

import PackageDescription

import class Foundation.FileManager
import class Foundation.ProcessInfo
import struct Foundation.URL

let catalystRelease = "1.24.2-catalyst.1"
let catalystArchiveName = "pod-archive-onnxruntime-c-\(catalystRelease).zip"
let localCatalystArchivePath = "artifacts/\(catalystArchiveName)"
let packageDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let hasLocalCatalystArchive = FileManager.default.fileExists(
  atPath: packageDirectory.appendingPathComponent(localCatalystArchivePath).path
)

let package = Package(
  name: "onnxruntime",
  platforms: [
    .iOS(.v15),
    .macOS(.v14),
  ],
  products: [
    .library(
      name: "onnxruntime",
      type: .static,
      targets: ["OnnxRuntimeBindings"]),
  ],
  dependencies: [],
  targets: [
    .target(
      name: "OnnxRuntimeBindings",
      dependencies: ["onnxruntime"],
      path: "objectivec",
      exclude: [
        "ReadMe.md", "format_objc.sh", "test", "docs",
        "ort_checkpoint.mm",
        "ort_checkpoint_internal.h",
        "ort_training_session_internal.h",
        "ort_training_session.mm",
        "include/ort_checkpoint.h",
        "include/ort_training_session.h",
        "include/onnxruntime_training.h",
      ],
      cxxSettings: [
        .define("SPM_BUILD")
      ]),
    .testTarget(
      name: "OnnxRuntimeBindingsTests",
      dependencies: ["OnnxRuntimeBindings"],
      path: "swift/OnnxRuntimeBindingsTests",
      resources: [
        .copy("Resources/single_add.basic.ort")
      ]),
  ],
  cxxLanguageStandard: .cxx17
)

// Add the ORT CocoaPods C/C++ pod archive as a binary target.
//
// There are 2 scenarios:
// - Target will be set to a released pod archive and its checksum.
//
// - Target will be set to a local pod archive.
//   This can be used to test with the latest (not yet released) ORT Objective-C source code.

// CI or local testing where you have built/obtained the pod archive matching the current source code.
// Requires the ORT_POD_LOCAL_PATH environment variable to be set to specify the location of the pod.
if let pod_archive_path = ProcessInfo.processInfo.environment["ORT_POD_LOCAL_PATH"] {
  // ORT_POD_LOCAL_PATH MUST be a path that is relative to Package.swift.
  //
  // To build locally, tools/ci_build/github/apple/build_and_assemble_apple_pods.py can be used
  // See https://onnxruntime.ai/docs/build/custom.html#ios
  //  Example command:
  //    python3 tools/ci_build/github/apple/build_and_assemble_apple_pods.py \
  //      --build-settings-file tools/ci_build/github/apple/default_full_apple_framework_build_settings.json
  //
  // This should produce the pod archive in build/apple_pod_staging, and ORT_POD_LOCAL_PATH can be set to
  // "build/apple_pod_staging/pod-archive-onnxruntime-c-???.zip" where '???' is replaced by the version info in the
  // actual filename.
  package.targets.append(Target.binaryTarget(name: "onnxruntime", path: pod_archive_path))

} else if hasLocalCatalystArchive {
  // Locally generated Catalyst release. `artifacts/` is gitignored.
  package.targets.append(
    Target.binaryTarget(name: "onnxruntime", path: localCatalystArchivePath)
  )
} else {
  // Fork release containing the official Apple frameworks plus Catalyst.
  package.targets.append(
    Target.binaryTarget(
      name: "onnxruntime",
      url:
        "https://github.com/johnW-ret/onnxruntime-swift-package-manager/releases/download/\(catalystRelease)/\(catalystArchiveName)",
      // SHA256 checksum
      checksum: "94c1abb42835ba66feab090bea010b7b3bae4ebffd29cb5307b6c2b4bd615c13")
  )
}
