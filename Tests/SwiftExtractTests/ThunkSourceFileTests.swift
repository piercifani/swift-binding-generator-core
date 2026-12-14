//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift.org project authors
// Licensed under Apache License v2.0
//
// See LICENSE.txt for license information
// See CONTRIBUTORS.txt for the list of Swift.org project authors
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//

import SwiftExtract
import Testing

/// A type's thunks go in an output named after one of this module's files, since a build expects
/// one output per input file of the module.
@Suite("Thunk source file")
struct ThunkSourceFileSuite {
  func analyzed() throws -> AnalysisResult {
    var deps = SourceDependencies()
    deps.swiftModuleInputs["DepModule"] = [
      makeInputFile("public struct Payload {}", path: "/fake/DepModule/Payload.swift")
    ]
    return try analyze(
      sources: [
        ("/fake/MyModule/Local.swift", "public struct Local {}"),
        (
          "/fake/MyModule/Payload+Doubling.swift",
          """
          import DepModule

          extension Payload {
            public func doubled() -> Int {}
          }
          extension Local {
            public func tripled() -> Int {}
          }
          """
        ),
        (
          "/fake/MyModule/Payload+Halving.swift",
          """
          import DepModule

          extension Payload {
            public func halved() -> Int {}
          }
          """
        ),
      ],
      moduleName: "MyModule",
      sourceDependencies: deps
    )
  }

  @Test func dependencyTypeUsesFirstExtendingFile() throws {
    let payload = try #require(try analyzed().extractedTypes["Payload"])
    #expect(payload.sourceFilePath == "/fake/DepModule/Payload.swift")
    #expect(payload.thunkSourceFilePath(swiftModuleName: "MyModule") == "/fake/MyModule/Payload+Doubling.swift")
  }

  @Test func ownTypeUsesDeclaringFile() throws {
    let local = try #require(try analyzed().extractedTypes["Local"])
    #expect(local.thunkSourceFilePath(swiftModuleName: "MyModule") == "/fake/MyModule/Local.swift")
  }
}
