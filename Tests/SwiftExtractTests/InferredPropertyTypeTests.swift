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

/// Properties without a type annotation are extracted when their initial value decides the type
/// without type checking, and skipped otherwise (https://github.com/swiftlang/swift-java/issues/539).
@Suite("Inferred property types")
struct InferredPropertyTypeSuite {
  let source = """
    public enum Style {
      case linear
      case custom(Int)
    }
    public struct Metadata {
      public var count: Int = 0
      public var name = "metadata"
      public static let standard = Metadata()
    }
    public struct Shelf {
      public struct Label {}
      public static let label: Label = Label()
    }
    public struct Loop {
      public static let first = Loop.second
      public static let second = Loop.first
    }
    public struct Token {
      public init(raw: String) {}
      public init?(checked: String) {}
      public init(validating: String) throws {}
      public init(fetching: String) async {}
    }
    public class Box {
      public init(size: Int = 1) {}
    }
    public class FishTank {
      public var capacity: Int = 10
    }
    public struct Tank<Fish> {
      public struct Filter {}

      public var fish: [Fish]
      public let filter = Filter()
      public init(fish: [Fish]) {}
    }
    public enum Feeding<Fish> {
      case none
      case some(Fish)
    }
    public struct Gauge {
      public var level: Int = 0
    }
    extension Gauge {
      public init?(reading: String) {}
    }
    public typealias Alias = Metadata
    public typealias IntTank = Tank<Int>

    public struct Event {
      public struct Payload {}

      // Inferred
      public let integer = 1
      public let negative = -1
      public let double = 1.5
      public let text = "text"
      public let flag = true
      public let style = Style.linear
      public let customStyle = Style.custom(2)
      public let metadata = Metadata()
      public let memberwise = Metadata(count: 2)
      public let token = Token(raw: "a")
      public let box = Box()
      public let sizedBox = Box(size: 2)
      public let payload = Payload()
      public static let empty = Self()
      public let width = 1, label = "fish"
      public let alias = Alias()
      public let numbers = [1, 2]
      public let styles = [Style.linear, Style.custom(1)]
      public let standard = Metadata.standard
      public let shelfLabel = Shelf.label
      public let count = Metadata().count
      public let name = Metadata.standard.name

      // Not inferred: the initial value may have another type than the one syntax suggests
      public let failable = Token(checked: "a")
      public let throwing = Token(validating: "a")
      public let asynchronous = Token(fetching: "a")
      public let parsed = Int("1")
      public let url = URL(string: "https://swift.org")
      public let computed = makeValue()
      public let unknownCase = Style.missing
      public let mixedArray = [1, 1.5]
      public let emptyArray = []
      public let unknownMember = Metadata().missing
      public let method = Metadata.standard.count.description
      public let loop = Loop.first
    }

    public struct Unsupported {
      // Not inferable from syntax at all
      public let caseConstructor = Style.custom
      public let extensionFailable = Gauge(reading: "1")
      public let nothing = nil
      public let implicitMember = .linear
      public let closure = { 1 }
      public let trailingClosure = Box() { }
      public let attempt = try Token(validating: "a")

      // Not supported yet
      public let genericInferredArguments = Tank(fish: [1])
      public let genericExplicitArguments = Tank<Int>(fish: [1])
      public let genericEnumCase = Feeding.some(1)
      public let genericEnumCaseExplicitArguments = Feeding<Int>.none
      public let negativeDouble = -1.5
      public let dictionary = ["a": 1]
      public let arithmetic = 1 + 2
      public let classImplicitInit = FishTank()
      public let explicitInit = Metadata.init()
      public let genericTypealias = IntTank(fish: [1])
      public let stdlibInit = String()
    }
    """

  func analyzeSource(
    config: (any SwiftExtractConfiguration)? = nil
  ) throws -> (result: AnalysisResult, sink: CollectingDiagnosticsSink) {
    let sink = CollectingDiagnosticsSink()
    let result = try analyze(
      sources: [("/fake/Source.swift", source)],
      moduleName: "Events",
      config: config,
      diagnosticsSink: sink
    )
    return (result, sink)
  }

  func getterTypes(of typeName: String, in result: AnalysisResult) throws -> [String: String] {
    let type = try #require(result.extractedTypes[typeName])
    var types: [String: String] = [:]
    for variable in type.variables where variable.apiKind == .getter {
      types[variable.name] = "\(variable.functionSignature.result.type)"
    }
    return types
  }

  @Test func unambiguousInitialValuesAreInferred() throws {
    let types = try getterTypes(of: "Event", in: analyzeSource().result)
    #expect(types["integer"] == "Int")
    #expect(types["negative"] == "Int")
    #expect(types["double"] == "Double")
    #expect(types["text"] == "String")
    #expect(types["flag"] == "Bool")
    #expect(types["style"] == "Style")
    #expect(types["customStyle"] == "Style")
    #expect(types["metadata"] == "Metadata")
    #expect(types["memberwise"] == "Metadata")
    #expect(types["token"] == "Token")
    #expect(types["box"] == "Box")
    #expect(types["sizedBox"] == "Box")
    #expect(types["payload"] == "Event.Payload")
    #expect(types["empty"] == "Event")
    #expect(types["width"] == "Int")
    #expect(types["label"] == "String")
    #expect(types["alias"] == "Metadata")
    #expect(types["numbers"] == "[Int]")
    #expect(types["styles"] == "[Style]")
    #expect(types["standard"] == "Metadata")
    #expect(types["shelfLabel"] == "Shelf.Label")
    #expect(types["count"] == "Int")
    #expect(types["name"] == "String")
  }

  @Test func inferenceCanBeDisabled() throws {
    let config = DefaultSwiftExtractConfiguration(swiftModule: "Events", inferUnannotatedPropertyTypes: false)
    let (result, sink) = try analyzeSource(config: config)
    let types = try getterTypes(of: "Event", in: result)
    let skipped = sink.diagnostics.map(\.declarationName)
    for name in ["integer", "text", "style", "customStyle", "metadata", "payload", "empty", "width", "label", "alias"] {
      #expect(types[name] == nil, "\(name) was inferred as \(types[name] ?? "")")
      #expect(skipped.contains("Event.\(name)"), "\(name) was skipped without a diagnostic")
    }
    // Annotated properties are extracted as before.
    #expect(try getterTypes(of: "Metadata", in: result)["count"] == "Int")
  }

  @Test func initialValuesThatMayHaveAnotherTypeAreSkipped() throws {
    let (result, sink) = try analyzeSource()
    let types = try getterTypes(of: "Event", in: result)
    let skipped = sink.diagnostics.map(\.declarationName)
    for name in [
      "failable", "throwing", "asynchronous", "parsed", "url", "computed", "unknownCase", "mixedArray", "emptyArray",
      "unknownMember", "method", "loop",
    ] {
      #expect(types[name] == nil, "\(name) was inferred as \(types[name] ?? "")")
      #expect(skipped.contains("Event.\(name)"), "\(name) was skipped without a diagnostic")
    }
  }

  /// Initial values whose type syntax alone can't decide, so they need a type annotation.
  ///
  /// - `caseConstructor`: an enum case with associated values that isn't called is a function,
  ///   `(Int) -> Style`, not a `Style`.
  /// - `extensionFailable`: initializers declared in extensions aren't visible here, so a call that
  ///   doesn't match the memberwise initializer may be an `init?` and produce a `Gauge?`.
  /// - `nothing`, `implicitMember`: the type comes from context, which an unannotated property lacks.
  /// - `closure`, `trailingClosure`, `attempt`: closures and `try` expressions are left out.
  @Test func initialValuesThatSyntaxCantDecideAreSkipped() throws {
    let (result, sink) = try analyzeSource()
    let types = try getterTypes(of: "Unsupported", in: result)
    let skipped = sink.diagnostics.map(\.declarationName)
    for name in [
      "caseConstructor", "extensionFailable", "nothing", "implicitMember", "closure", "trailingClosure", "attempt",
    ] {
      #expect(types[name] == nil, "\(name) was inferred as \(types[name] ?? "")")
      #expect(skipped.contains("Unsupported.\(name)"), "\(name) was skipped without a diagnostic")
    }
  }

  /// Initial values whose type isn't inferred yet, though it could be in the future. They are
  /// skipped and reported as missing a type annotation, like before inference was added.
  ///
  /// - Generic types: `Tank(fish: [1])` is a `Tank<Int>` and `Feeding.some(1)` a `Feeding<Int>`, so
  ///   the generic arguments would have to be inferred from the arguments. When they're spelled
  ///   out, as in `Tank<Int>(fish: [1])`, `Feeding<Int>.none` or a typealias to `Tank<Int>`, the
  ///   type could be taken from the syntax. A type nested in a generic type, like `Filter()` in
  ///   `Tank<Fish>`, is a `Tank<Fish>.Filter`, which would need the enclosing generic arguments.
  /// - `-1.5`: like `-1`, a negated float literal could be a `Double`.
  /// - `["a": 1]`: a dictionary literal whose keys and values are all literals of one kind could be
  ///   `[String: Int]`.
  /// - `1 + 2`: arithmetic on literals of one kind could take the literal's default type, as long
  ///   as no custom operator overload is in scope.
  /// - `FishTank()`: a class whose stored properties all have initial values gets an implicit
  ///   `init()`, like a struct's memberwise initializer.
  /// - `Metadata.init()`: an explicit `.init` is the same call as `Metadata()`.
  /// - `String()`: standard library initializers that can't fail could be listed explicitly.
  @Test func initialValuesNotSupportedYetAreSkipped() throws {
    let (result, sink) = try analyzeSource()
    let types = try getterTypes(of: "Unsupported", in: result)
    let skipped = sink.diagnostics.map(\.declarationName)
    for name in [
      "genericInferredArguments", "genericExplicitArguments", "genericEnumCase", "genericEnumCaseExplicitArguments",
      "negativeDouble", "dictionary", "arithmetic", "classImplicitInit", "explicitInit", "genericTypealias",
      "stdlibInit",
    ] {
      #expect(types[name] == nil, "\(name) was inferred as \(types[name] ?? "")")
      #expect(skipped.contains("Unsupported.\(name)"), "\(name) was skipped without a diagnostic")
    }

    let tankTypes = try getterTypes(of: "Tank", in: result)
    #expect(tankTypes["filter"] == nil, "filter was inferred as \(tankTypes["filter"] ?? "")")
    #expect(skipped.contains("Tank.filter"), "filter was skipped without a diagnostic")
  }
}
