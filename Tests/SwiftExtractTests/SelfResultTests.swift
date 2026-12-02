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

/// `Self` as the result of a concrete type's member is that type.
@Suite("Self results")
struct SelfResultSuite {
  let source = """
    public struct Theme {
      public static func standard(id: Int) -> Self {}
      public func copy() -> Self {}
      public static func named(_ name: String) -> Self? {}
    }
    public enum Mode {
      case light
      public static func fallback() -> Self {}
    }
    public final class Session {
      public static func current() -> Self {}
    }
    extension Theme {
      public func dimmed() -> Self {}
    }
    public protocol Copyable {
      func duplicate() -> Self
    }
    """

  func analyzed() throws -> AnalysisResult {
    try analyze(sources: [("/fake/Source.swift", source)], moduleName: "Themes")
  }

  func resultType(_ type: String, _ method: String) throws -> String? {
    let extracted = try #require(try analyzed().extractedTypes[type])
    return extracted.methods.first { $0.name == method }.map { "\($0.functionSignature.result.type)" }
  }

  @Test func structEnumAndClassMembers() throws {
    #expect(try resultType("Theme", "standard") == "Theme")
    #expect(try resultType("Theme", "copy") == "Theme")
    #expect(try resultType("Mode", "fallback") == "Mode")
    #expect(try resultType("Session", "current") == "Session")
  }

  @Test func optionalSelf() throws {
    #expect(try resultType("Theme", "named") == "Theme?")
  }

  @Test func extensionMembers() throws {
    #expect(try resultType("Theme", "dimmed") == "Theme")
  }

  @Test func protocolRequirementsAreUnchanged() throws {
    // In a protocol, `Self` is the conforming type, which isn't known here.
    #expect(try resultType("Copyable", "duplicate") != "Copyable")
  }
}
