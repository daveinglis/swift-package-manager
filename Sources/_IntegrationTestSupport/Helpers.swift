//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2014 - 2025 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

import Foundation
package import Testing
package import _InternalTestSupport
import enum TSCUtility.Git
public import Basics
package import Subprocess

package typealias ShReturnType = (stdout: String, stderr: String, returnCode: TerminationStatus)

public func sdkRoot() async -> AbsolutePath? {
    if let environmentPath = ProcessInfo.processInfo.environment["SDK_ROOT"] {
        return try! AbsolutePath(validating: environmentPath)
    }

    #if os(macOS)
    let result = try! await runProcess(arguments: ["xcrun", "--sdk", "macosx", "--show-sdk-path"])
    let sdkRoot = try! AbsolutePath(validating: result.utf8Output().spm_chomp())
    return sdkRoot
    #else
    return nil
    #endif
}

public func toolchainPath() async -> AbsolutePath {
    if let environmentPath = ProcessInfo.processInfo.environment["TOOLCHAIN_PATH"] {
        return try! AbsolutePath(validating: environmentPath)
    }

    #if os(macOS)
    let swiftcPath = try! AbsolutePath(
        validating: try! await sh("xcrun", "--find", "swift").stdout.spm_chomp()
    )
    #elseif os(Windows)
    let swiftcPath = try! AbsolutePath(validating: try! await sh("where.exe", "swift.exe").stdout.spm_chomp())
    #else
    let swiftcPath = try! AbsolutePath(validating: try! await sh("which", "swift").stdout.spm_chomp())
    #endif
    let toolchainPath = swiftcPath.parentDirectory.parentDirectory.parentDirectory
    return toolchainPath
}

public func clang() async -> AbsolutePath {
    if let environmentPath = ProcessInfo.processInfo.environment["CLANG_PATH"] {
        return try! AbsolutePath(validating: environmentPath)
    }

    let clangPath = await toolchainPath().appending(components: "usr", "bin", "clang")
    return clangPath
}

public func xcodebuild() async -> AbsolutePath {
    #if os(macOS)
    let xcodebuildPath = try! AbsolutePath(
        validating: try! await sh("xcrun", "--find", "xcodebuild").stdout.spm_chomp()
    )
    return xcodebuildPath
    #else
    fatalError("should not be used on other platforms than macOS")
    #endif
}

@discardableResult
package func sh(
    _ arguments: CustomStringConvertible...,
    env: [String: String] = [:],
    workingDirectory: AbsolutePath? = nil,
    sourceLocation: SourceLocation = #_sourceLocation,
) async throws -> ShReturnType {
    let args = arguments.map(\.description)
    let result = try await _sh(arguments, env: env, workingDirectory: workingDirectory)
    let stdout = result.utf8Output()
    let stderr = result.utf8stderrOutput()

    if !result.isSuccess {
        let debugDescription = """
            command: \(args.joined(separator: " "))

            stdout:
            \(stdout)

            stderr:
            \(stderr)
            """
        Issue
            .record(
                Comment(
                    "Command failed with exit code: \(result.terminationStatus) - \(debugDescription)"
                ),
                sourceLocation: sourceLocation,
            )
    }

    return (stdout, stderr, result.terminationStatus)
}

@discardableResult
package func _sh(
    _ arguments: [CustomStringConvertible],
    env: [String: String] = [:],
    workingDirectory: AbsolutePath? = nil
) async throws -> ProcessOutput {
    var environment = Basics.Environment()

    if let sdkRoot = await sdkRoot() {
        environment["SDKROOT"] = sdkRoot.pathString
    }

    for (varName, value) in env {
        environment[EnvironmentKey(varName)] = value
    }

    let result = try await runProcess(
        arguments: arguments.map(\.description),
        environment: environment,
        workingDirectory: workingDirectory
    )
    return result
}

public func binaryTargetsFixture(_ closure: (AbsolutePath) async throws -> Void) async throws {
    try await fixture(name: "BinaryTargets", removeFixturePathOnDeinit: false) { fixturePath in
        let inputsPath = fixturePath.appending(component: "Inputs")
        let packagePath = fixturePath.appending(component: "TestBinary")
        let clangPath = await clang()
        let xcodebuildPath = await xcodebuild()

        // Generating StaticLibrary.xcframework.
        try await withTemporaryDirectory { tmpDir in
            let subpath = inputsPath.appending(component: "StaticLibrary")
            let sourcePath = subpath.appending(component: "StaticLibrary.m")
            let headersPath = subpath.appending(component: "include")
            let libraryPath = tmpDir.appending(component: "libStaticLibrary.a")
            try await sh(
                clangPath, "-c", sourcePath, "-I", headersPath, "-fobjc-arc", "-fmodules", "-o",
                libraryPath
            )
            let xcframeworkPath = packagePath.appending(component: "StaticLibrary.xcframework")
            try await sh(
                xcodebuildPath, "-create-xcframework", "-library", libraryPath, "-headers", headersPath,
                "-output", xcframeworkPath
            )
        }

        // Generating DynamicLibrary.xcframework.
        try await withTemporaryDirectory { tmpDir in
            let subpath = inputsPath.appending(component: "DynamicLibrary")
            let sourcePath = subpath.appending(component: "DynamicLibrary.m")
            let headersPath = subpath.appending(component: "include")
            let libraryPath = tmpDir.appending(component: "libDynamicLibrary.dylib")
            try await sh(
                clangPath, sourcePath, "-I", headersPath, "-fobjc-arc", "-fmodules", "-dynamiclib",
                "-o", libraryPath
            )
            let xcframeworkPath = packagePath.appending(component: "DynamicLibrary.xcframework")
            try await sh(
                xcodebuildPath, "-create-xcframework", "-library", libraryPath, "-headers", headersPath,
                "-output", xcframeworkPath
            )
        }

        // Generating SwiftFramework.xcframework.
        try await withTemporaryDirectory { tmpDir in
            let subpath = inputsPath.appending(component: "SwiftFramework")
            let projectPath = subpath.appending(component: "SwiftFramework.xcodeproj")
            try await sh(
                xcodebuildPath, "-project", projectPath, "-scheme", "SwiftFramework",
                "-derivedDataPath", tmpDir, "COMPILER_INDEX_STORE_ENABLE=NO", "DEPLOYMENT_LOCATION=NO"
            )
            let frameworkPath = try AbsolutePath(
                validating: "Build/Products/Debug/SwiftFramework.framework",
                relativeTo: tmpDir
            )
            let xcframeworkPath = packagePath.appending(component: "SwiftFramework.xcframework")
            try await sh(
                xcodebuildPath, "-create-xcframework", "-framework", frameworkPath, "-output",
                xcframeworkPath
            )
        }

        try await closure(packagePath)
    }
}
