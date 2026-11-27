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

@Suite("Variable bindings")
struct VariableBindingsSuite {

  @Test func everyBindingOfAVariableDeclarationIsExtracted() throws {
    let sink = CollectingDiagnosticsSink()
    let result = try analyze(
      sources: [
        (
          "/fake/Tank.swift",
          """
          public struct Tank {
            public var width: Int = 1, label: String = ""
            public var depth, height: Double
            public let volume = computeVolume(), capacity: Int = 2
          }
          """
        )
      ],
      moduleName: "Aquarium",
      diagnosticsSink: sink
    )

    let tank = try #require(result.extractedTypes["Tank"])
    let getters = tank.variables.filter { $0.apiKind == .getter }
    #expect(getters.map(\.name) == ["width", "label", "depth", "height", "capacity"])
    #expect(getters.map(\.functionSignature.result.type.description) == ["Int", "String", "Double", "Double", "Int"])
    #expect(tank.variables.filter { $0.apiKind == .setter }.map(\.name) == ["width", "label", "depth", "height"])

    // `volume` has no type annotation and its type can't be inferred, so only it is skipped.
    #expect(sink.diagnostics.map(\.declarationName) == ["Tank.volume"])
  }
}
