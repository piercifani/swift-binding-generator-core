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

/// A closure that ends up stored, as an enum's associated value or in a variable, is escaping even
/// though its declaration doesn't (and, for associated values, can't) say `@escaping`.
@Suite("Stored closures are escaping")
struct StoredClosureEscapingSuite {
  let source = """
    public enum Action {
      case custom((Int) -> Void)
      case labeled(handler: () -> Void, id: Int)
    }
    public struct Handlers {
      public var onTap: () -> Void
      public func run(_ body: () -> Void) {}
    }
    """

  func analyzed() throws -> AnalysisResult {
    try analyze(sources: [("/fake/Source.swift", source)], moduleName: "Actions")
  }

  @Test func enumCasePayloads() throws {
    let action = try #require(try analyzed().extractedTypes["Action"])
    for enumCase in action.cases {
      let closures = enumCase.caseFunction.functionSignature.parameters.compactMap(\.type.functionType)
      #expect(closures.count == 1)
      let allEscaping = closures.allSatisfy { $0.isEscaping }
      #expect(allEscaping, "\(enumCase.name)")
    }
  }

  @Test func propertySetterNewValue() throws {
    let handlers = try #require(try analyzed().extractedTypes["Handlers"])
    let setter = try #require(handlers.variables.first { $0.name == "onTap" && $0.apiKind == .setter })
    #expect(setter.functionSignature.parameters[0].type.functionType?.isEscaping == true)
  }

  @Test func functionParametersAreUnchanged() throws {
    let handlers = try #require(try analyzed().extractedTypes["Handlers"])
    let run = try #require(handlers.methods.first { $0.name == "run" })
    #expect(run.functionSignature.parameters[0].type.functionType?.isEscaping == false)
  }
}

extension SwiftType {
  fileprivate var functionType: SwiftFunctionType? {
    if case .function(let functionType) = self { return functionType }
    return nil
  }
}
