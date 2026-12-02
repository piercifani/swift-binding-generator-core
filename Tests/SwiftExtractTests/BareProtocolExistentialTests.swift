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

/// In Swift 5 mode a protocol used as a value type means `any P`, with or without `any`.
@Suite("Bare protocols are existentials")
struct BareProtocolExistentialSuite {
  let source = """
    public protocol Client {
      func send()
    }
    public struct Service {
      public init(client: Client) {}
      public var client: Client
      public var optionalClient: Client?
      public func use(client: Client) {}
      public func makeClient() -> Client {}
      public func clients() -> [Client] {}
      public func onClient(_ handler: (Client) -> Void) {}
      public func explicit(client: any Client) {}
      public func opaque(client: some Client) {}
      public func generic<C: Client>(client: C) {}
      public func metatype(type: Client.Type) {}
    }
    """

  func service() throws -> ExtractedNominalType {
    let result = try analyze(sources: [("/fake/Source.swift", source)], moduleName: "Services")
    return try #require(result.extractedTypes["Service"])
  }

  func method(_ name: String) throws -> ExtractedFunc {
    try #require(try service().methods.first { $0.name == name })
  }

  @Test func parametersAndResults() throws {
    #expect(try method("use").functionSignature.parameters[0].type.isExistential)
    #expect(try method("makeClient").functionSignature.result.type.isExistential)
    #expect(try method("explicit").functionSignature.parameters[0].type.isExistential)
  }

  @Test func initializerParameters() throws {
    let initializer = try #require(try service().initializers.first)
    #expect(initializer.functionSignature.parameters[0].type.isExistential)
  }

  @Test func properties() throws {
    let getters = try service().variables.filter { $0.apiKind == .getter }
    let client = try #require(getters.first { $0.name == "client" })
    #expect(client.functionSignature.result.type.isExistential)
    let optional = try #require(getters.first { $0.name == "optionalClient" })
    #expect(optional.functionSignature.result.type.wrappedType?.isExistential == true)
  }

  @Test func nestedPositions() throws {
    let array = try method("clients").functionSignature.result.type
    #expect(array.wrappedType?.isExistential == true)

    guard case .function(let handler) = try method("onClient").functionSignature.parameters[0].type else {
      Issue.record("expected a function type")
      return
    }
    #expect(handler.parameters[0].type.isExistential)
  }

  @Test func opaqueGenericAndMetatypeAreUnchanged() throws {
    #expect(try method("opaque").functionSignature.parameters[0].type.isOpaque)
    #expect(try !method("generic").functionSignature.parameters[0].type.isExistential)
    guard case .metatype = try method("metatype").functionSignature.parameters[0].type else {
      Issue.record("expected a metatype")
      return
    }
  }
}

extension SwiftType {
  fileprivate var isExistential: Bool {
    if case .existential = self { return true }
    return false
  }

  fileprivate var isOpaque: Bool {
    if case .opaque = self { return true }
    return false
  }

  /// The single generic argument of `Optional<T>` or `Array<T>`.
  fileprivate var wrappedType: SwiftType? {
    guard case .nominal(let nominal) = self, nominal.genericArguments.count == 1 else { return nil }
    return nominal.genericArguments[0]
  }
}
