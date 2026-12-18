//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2021 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

package import Basics
import Foundation
public import PackageModel
import Workspace

import struct TSCBasic.ByteString
import struct TSCBasic.StringError
import struct TSCUtility.SerializedDiagnostics

#if os(macOS)
package func macOSBundleRoot() throws -> AbsolutePath {
    for bundle in Bundle.allBundles where bundle.bundlePath.hasSuffix(".xctest") {
        return try AbsolutePath(validating: bundle.bundlePath).parentDirectory
    }
    if let testBundlePath = nextItem(in: ProcessInfo.processInfo.arguments, after: "--test-bundle-path") {
        let binDir = AbsolutePath(testBundlePath).parentDirectory.parentDirectory.parentDirectory.parentDirectory
        return binDir
    }
    fatalError("Unable to find macOS bundle root")
}
#endif

package func resolveBinDir() throws -> AbsolutePath {
#if os(macOS)
    return try macOSBundleRoot()
#else
    guard let cwd = localFileSystem.currentWorkingDirectory else {
        fatalError("Current working directory unavailable!")
    }
    return try AbsolutePath(validating: CommandLine.arguments[0], relativeTo: cwd).parentDirectory
#endif
}

extension SwiftSDK {
    public static var `default`: Self {
        get throws {
            let binDir = try resolveBinDir()
            return try! SwiftSDK.hostSwiftSDK(binDir, environment: .current)
        }
    }
}

extension UserToolchain {
    public static var `default`: Self {
        get throws {
            return try .init(swiftSDK: SwiftSDK.default, environment: .current, fileSystem: localFileSystem)
        }
    }
}

extension UserToolchain {
    /// Helper function to determine if async await actually works in the current environment.
    public func supportsSwiftConcurrency() -> Bool {
        return true
    }

    /// Helper function to determine whether serialized diagnostics work properly in the current environment.
    public func supportsSerializedDiagnostics(otherSwiftFlags: [String] = []) async -> Bool {
        do {
            try await testWithTemporaryDirectory { tmpPath in
                let inputPath = tmpPath.appending("best.swift")
                try localFileSystem.writeFileContents(inputPath, string: "func foo() -> Bool {\nvar unused: Int\nreturn true\n}\n")
                let outputPath = tmpPath.appending("foo")
                let serializedDiagnosticsPath = tmpPath.appending("out.dia")
                let toolchainPath = self.swiftCompilerPath.parentDirectory.parentDirectory
                try await runProcessCheckingNonZeroExit(
                    arguments: [
                        "/usr/bin/xcrun", "--toolchain", toolchainPath.pathString,
                        "swiftc",
                        inputPath.pathString,
                        "-Xfrontend", "-serialize-diagnostics-path",
                        "-Xfrontend", serializedDiagnosticsPath.pathString,
                        "-g",
                        "-o", outputPath.pathString
                    ] + otherSwiftFlags
                )
                try await runProcessCheckingNonZeroExit(arguments: [outputPath.pathString])

                let diaFileContents = try localFileSystem.readFileContents(serializedDiagnosticsPath)
                let diagnosticsSet = try SerializedDiagnostics(bytes: diaFileContents)
                if diagnosticsSet.diagnostics.isEmpty {
                    throw StringError("does not support diagnostics")
                }
            }
            return true
        } catch {
            return false
        }
    }

    public func supportsFuzzerSanitizer() -> Bool {
        guard let resourcePath = self.runtimeResourcePath else {
            return false
        }
        let triple = self.targetTriple
        let clangLibPath: AbsolutePath
        let runtimeName: String
        if triple.isDarwin(), let platform = triple.darwinPlatform {
            clangLibPath = resourcePath.appending(components: "clang", "lib", "darwin")
            runtimeName = "libclang_rt.fuzzer_\(platform.libraryNameSuffix).a"
        } else if triple.isLinux() {
            let environment = triple.environment == .android ? "-android" : ""
            clangLibPath = resourcePath.appending(components: "clang", "lib", "linux")
            runtimeName = "libclang_rt.fuzzer-\(triple.archName)\(environment).a"
        } else {
            return false
        }
        return localFileSystem.exists(clangLibPath.appending(runtimeName))
    }

    /// Helper function to determine whether we should run SDK-dependent tests.
    public func supportsSDKDependentTests() -> Bool {
        return ProcessInfo.processInfo.environment["SWIFTCI_DISABLE_SDK_DEPENDENT_TESTS"] == nil
    }
}
