//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2025 Apple Inc. and the Swift.org project authors
// Licensed under Apache License v2.0
//
// See LICENSE.txt for license information
// See CONTRIBUTORS.txt for the list of Swift.org project authors
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//

import SwiftSyntax
import SwiftSyntaxBuilder

public enum SwiftGenericRequirement: Equatable {
  case inherits(SwiftType, SwiftType)
  case equals(SwiftType, SwiftType)
}

/// Provides a complete signature for a Swift function, which includes its
/// parameters and return type.
public struct SwiftFunctionSignature: Equatable {
  public var selfParameter: SwiftSelfParameter?
  public var parameters: [SwiftParameter]
  public var result: SwiftResult
  public var effectSpecifiers: [SwiftEffectSpecifier]
  public var thrownTypedError: SwiftType?
  public var genericParameters: [SwiftGenericParameterDeclaration]
  public var genericRequirements: [SwiftGenericRequirement]

  public var isNonisolated: Bool = false

  public var isDistributed: Bool = false

  public var isAsync: Bool {
    effectSpecifiers.contains(.async)
  }

  public var isImplicitlyAsync: Bool {
    guard !isAsync, !isNonisolated, case .instance(_, let selfType) = selfParameter else {
      return false
    }
    return selfType.isActor
  }

  public var isThrowing: Bool {
    effectSpecifiers.contains(.throws)
  }

  public var isImplicitlyThrowing: Bool {
    !isThrowing && isDistributed
  }

  public var isTypedThrowing: Bool {
    thrownTypedError != nil
  }

  /// Whether any parameter is variadic (`T...`).
  public var hasVariadicParams: Bool {
    parameters.contains(where: \.isVariadic)
  }

  /// Whether any parameter is marked `isolated`.
  public var isIsolated: Bool {
    parameters.contains(where: \.isIsolated)
  }

  public init(
    selfParameter: SwiftSelfParameter? = nil,
    parameters: [SwiftParameter],
    result: SwiftResult,
    effectSpecifiers: [SwiftEffectSpecifier],
    thrownTypedError: SwiftType? = nil,
    genericParameters: [SwiftGenericParameterDeclaration],
    genericRequirements: [SwiftGenericRequirement]
  ) {
    self.selfParameter = selfParameter
    self.parameters = parameters
    self.result = result
    self.effectSpecifiers = effectSpecifiers
    self.thrownTypedError = thrownTypedError
    self.genericParameters = genericParameters
    self.genericRequirements = genericRequirements
  }
}

/// Describes the "self" parameter of a Swift function signature.
public enum SwiftSelfParameter: Equatable {
  /// 'self' is an instance parameter.
  case instance(convention: SwiftParameterConvention, swiftType: SwiftType)

  /// 'self' is a metatype for a static method. We only need the type to
  /// form the call.
  case staticMethod(SwiftType)

  /// 'self' is the type for a call to a class method. We only need the type
  /// to form the call.
  case classMethod(SwiftType)

  /// 'self' is the type for a call to an initializer. We only need the type
  /// to form the call.
  case initializer(SwiftType)

  public var selfType: SwiftType {
    get {
      switch self {
      case .instance(_, let swiftType), .staticMethod(let swiftType), .classMethod(let swiftType),
        .initializer(let swiftType):
        return swiftType
      }
    }
    set {
      switch self {
      case .instance(let convention, _):
        self = .instance(convention: convention, swiftType: newValue)
      case .staticMethod:
        self = .staticMethod(newValue)
      case .classMethod:
        self = .classMethod(newValue)
      case .initializer:
        self = .initializer(newValue)
      }
    }
  }
}

extension SwiftFunctionSignature {
  public init(
    _ node: InitializerDeclSyntax,
    enclosingType: SwiftType?,
    lookupContext: SwiftTypeLookupContext
  ) throws {
    guard let enclosingType else {
      throw SwiftFunctionTranslationError.missingEnclosingType(node)
    }

    let (genericParams, genericRequirements) = try Self.translateGenericParameters(
      parameterClause: node.genericParameterClause,
      whereClause: node.genericWhereClause,
      lookupContext: lookupContext
    )
    let (parameters, effectSpecifiers, thrownTypedError) = try Self.translateFunctionSignature(
      node.signature,
      lookupContext: lookupContext
    )

    let type: SwiftType =
      if node.optionalMark != nil {
        SwiftKnownTypes(symbolTable: lookupContext.symbolTable)
          .optionalSugar(enclosingType)
      } else {
        enclosingType
      }

    self.init(
      selfParameter: .initializer(enclosingType),
      parameters: parameters,
      result: SwiftResult(convention: .direct, type: type),
      effectSpecifiers: effectSpecifiers,
      thrownTypedError: thrownTypedError,
      genericParameters: genericParams,
      genericRequirements: genericRequirements
    )
    self.spellBareProtocolsAsExistentials()
  }

  public init(
    _ node: EnumCaseElementSyntax,
    enclosingType: SwiftType,
    lookupContext: SwiftTypeLookupContext
  ) throws {
    // An associated value is stored in the enum, so a closure payload is always escaping.
    let parameters = try node.parameterClause?.parameters.map { param in
      var parameter = try SwiftParameter(param, lookupContext: lookupContext)
      if case .function(var functionType) = parameter.type {
        functionType.isEscaping = true
        parameter.type = .function(functionType)
      }
      return parameter
    }

    self.init(
      selfParameter: .initializer(enclosingType),
      parameters: parameters ?? [],
      result: SwiftResult(convention: .direct, type: enclosingType),
      effectSpecifiers: [],
      genericParameters: [],
      genericRequirements: []
    )
  }

  public init(
    _ node: FunctionDeclSyntax,
    enclosingType: SwiftType?,
    lookupContext: SwiftTypeLookupContext
  ) throws {
    let (genericParams, genericRequirements) = try Self.translateGenericParameters(
      parameterClause: node.genericParameterClause,
      whereClause: node.genericWhereClause,
      lookupContext: lookupContext
    )

    // If this is a member of a type, so we will have a self parameter. Figure out the
    // type and convention for the self parameter.
    let selfParameter: SwiftSelfParameter?
    if let enclosingType {
      var isMutating = false
      var isConsuming = false
      var isStatic = false
      var isClass = false
      for modifier in node.modifiers {
        switch modifier.name.tokenKind {
        case .keyword(.mutating): isMutating = true
        case .keyword(.static): isStatic = true
        case .keyword(.class): isClass = true
        case .keyword(.consuming): isConsuming = true
        default: break
        }
      }

      if isStatic {
        selfParameter = .staticMethod(enclosingType)
      } else if isClass {
        selfParameter = .classMethod(enclosingType)
      } else {
        selfParameter = .instance(
          convention: isMutating ? .inout : isConsuming ? .consuming : .byValue,
          swiftType: enclosingType
        )
      }
    } else {
      selfParameter = nil
    }

    // Translate the function signature
    let (parameters, effectSpecifiers, thrownTypedError) = try Self.translateFunctionSignature(
      node.signature,
      lookupContext: lookupContext
    )

    // Translate the result type.
    let result: SwiftResult
    if let resultType = node.signature.returnClause?.type {
      result = try SwiftResult(
        convention: .direct,
        type: Self.concreteSelfType(resultType, enclosingType: enclosingType, lookupContext: lookupContext)
          ?? SwiftType(resultType, lookupContext: lookupContext)
      )
    } else {
      result = .void
    }

    self.init(
      selfParameter: selfParameter,
      parameters: parameters,
      result: result,
      effectSpecifiers: effectSpecifiers,
      thrownTypedError: thrownTypedError,
      genericParameters: genericParams,
      genericRequirements: genericRequirements
    )

    self.isNonisolated =
      node.modifiers.contains { $0.name.tokenKind == .keyword(.nonisolated) }
      || node.attributes.contains { attribute in
        attribute.as(AttributeSyntax.self)?
          .attributeName.as(IdentifierTypeSyntax.self)?.name.text == "concurrent"
      }

    self.isDistributed = node.modifiers.contains { $0.name.tokenKind == .keyword(.distributed) }
    self.spellBareProtocolsAsExistentials()
  }

  /// `Self` or `Self?` as a result of a struct's, an enum's or a class's member: the type itself. In a
  /// protocol, `Self` is the conforming type, which isn't known.
  static func concreteSelfType(
    _ type: TypeSyntax,
    enclosingType: SwiftType?,
    lookupContext: SwiftTypeLookupContext
  ) -> SwiftType? {
    guard let enclosingType, case .nominal(let nominal) = enclosingType, !nominal.isProtocol else {
      return nil
    }
    if let identifier = type.as(IdentifierTypeSyntax.self), identifier.name.text == "Self" {
      return enclosingType
    }
    if let optional = type.as(OptionalTypeSyntax.self),
      let identifier = optional.wrappedType.as(IdentifierTypeSyntax.self), identifier.name.text == "Self"
    {
      return SwiftKnownTypes(symbolTable: lookupContext.symbolTable).optionalSugar(enclosingType)
    }
    return nil
  }

  public static func translateGenericParameters(
    parameterClause: GenericParameterClauseSyntax?,
    whereClause: GenericWhereClauseSyntax?,
    lookupContext: SwiftTypeLookupContext
  ) throws -> (parameters: [SwiftGenericParameterDeclaration], requirements: [SwiftGenericRequirement]) {
    var params: [SwiftGenericParameterDeclaration] = []
    var requirements: [SwiftGenericRequirement] = []

    // Parameter clause
    if let parameterClause {
      for parameterNode in parameterClause.parameters {
        guard parameterNode.specifier == nil else {
          throw SwiftFunctionTranslationError.genericParameterSpecifier(parameterNode)
        }
        let param =
          try lookupContext.typeDeclaration(for: parameterNode, sourceFilePath: "FIXME_HAS_NO_PATH.swift")
          as! SwiftGenericParameterDeclaration
        params.append(param)
        if let inheritedNode = parameterNode.inheritedType {
          let inherited = try SwiftType(inheritedNode, lookupContext: lookupContext)
          requirements.append(.inherits(.genericParameter(param), inherited))
        }
      }
    }

    // Where clause
    if let whereClause {
      for requirementNode in whereClause.requirements {
        let requirement: SwiftGenericRequirement
        switch requirementNode.requirement {
        case .conformanceRequirement(let conformance):
          requirement = .inherits(
            try SwiftType(conformance.leftType, lookupContext: lookupContext),
            try SwiftType(conformance.rightType, lookupContext: lookupContext)
          )
        case .sameTypeRequirement(let sameType):
          guard let leftType = sameType.leftType.as(TypeSyntax.self) else {
            throw SwiftFunctionTranslationError.expressionInGenericRequirement(requirementNode)
          }
          guard let rightType = sameType.rightType.as(TypeSyntax.self) else {
            throw SwiftFunctionTranslationError.expressionInGenericRequirement(requirementNode)
          }
          requirement = .equals(
            try SwiftType(leftType, lookupContext: lookupContext),
            try SwiftType(rightType, lookupContext: lookupContext)
          )
        case .layoutRequirement:
          throw SwiftFunctionTranslationError.layoutRequirement(requirementNode)
        }
        requirements.append(requirement)
      }
    }

    return (params, requirements)
  }

  /// Translate the function signature, returning the list of translated
  /// parameters, its effect specifiers, and the error type of a typed
  /// `throws(E)` clause if present.
  public static func translateFunctionSignature(
    _ signature: FunctionSignatureSyntax,
    lookupContext: SwiftTypeLookupContext
  ) throws -> (
    parameters: [SwiftParameter],
    effectSpecifiers: [SwiftEffectSpecifier],
    thrownTypedError: SwiftType?
  ) {
    var effectSpecifiers = [SwiftEffectSpecifier]()
    if signature.effectSpecifiers?.throwsClause != nil {
      effectSpecifiers.append(.throws)
    }
    if signature.effectSpecifiers?.asyncSpecifier != nil {
      effectSpecifiers.append(.async)
    }

    let thrownTypedError = SwiftType.thrownTypedError(
      from: signature.effectSpecifiers?.throwsClause,
      lookupContext: lookupContext
    )

    let parameters = try signature.parameterClause.parameters.map { param in
      try SwiftParameter(param, lookupContext: lookupContext)
    }

    return (parameters, effectSpecifiers, thrownTypedError)
  }

  /// The type of an unannotated variable, in the cases where its initial value decides it without
  /// type checking:
  /// - a literal: `42`, `-1`, `1.5`, `"text"`, `true`;
  /// - an enum case: `Style.linear`, `Style.custom(2)`;
  /// - an initializer call `T(...)` (or `A.B(...)`, `Self(...)`), when `T` is declared in the analyzed
  ///   sources and the initializer it calls can't fail: a matching `init` that isn't `init?`, `init!`,
  ///   `throws` or `async`, or a struct's implicit memberwise initializer;
  /// - an array literal whose elements all have the same such type: `[1, 2]`, `[Style.linear]`;
  /// - a property declared in the body of a type, read from the type or from a value whose type is
  ///   decided like this: `Metadata.standard`, `Metadata().count`. Its type is its annotation, or is
  ///   decided by its own initial value the same way.
  ///
  /// Generic types are left out, since the expression doesn't spell out their generic arguments:
  /// `Tank(fish: [1])` is a `Tank<Int>`.
  ///
  /// Anything else, such as `makeValue()` or `URL(string:)`, still needs a type annotation.
  static func inferredType(
    of expr: ExprSyntax,
    enclosingType: SwiftType?,
    lookupContext: SwiftTypeLookupContext,
    depth: Int = 0
  ) -> SwiftType? {
    // Reading a property follows its initial value, which can read another property. Stop after a few
    // steps so properties that refer to each other in a cycle (which Swift rejects) can't recurse forever.
    guard depth < 8 else {
      return nil
    }
    let knownTypes = SwiftKnownTypes(symbolTable: lookupContext.symbolTable)
    if expr.is(IntegerLiteralExprSyntax.self) {
      return knownTypes.int
    }
    if let prefix = expr.as(PrefixOperatorExprSyntax.self), prefix.operator.text == "-",
      prefix.expression.is(IntegerLiteralExprSyntax.self)
    {
      return knownTypes.int
    }
    if expr.is(FloatLiteralExprSyntax.self) {
      return knownTypes.double
    }
    if expr.is(StringLiteralExprSyntax.self) {
      return knownTypes.string
    }
    if expr.is(BooleanLiteralExprSyntax.self) {
      return knownTypes.bool
    }

    let call = expr.as(FunctionCallExprSyntax.self)
    if let call, call.trailingClosure != nil || !call.additionalTrailingClosures.isEmpty {
      return nil
    }
    let callee = call?.calledExpression ?? expr

    // `T(...)`, when the initializer it calls can't fail. Standard library and Foundation types are
    // left out: their initializers aren't declared in the analyzed sources, and many of them can fail
    // (`Int("1")`, `URL(string:)`).
    if let call, let type = namedType(callee, enclosingType: enclosingType, lookupContext: lookupContext),
      case .nominal(let nominal) = type
    {
      let decl = nominal.nominalTypeDecl
      let labels = call.arguments.map { $0.label?.text ?? "_" }
      if decl.knownTypeKind == nil && !decl.isUnresolvedTypePlaceholder
        && decl.hasInitializer(labels: labels)
        && !decl.hasFailableInitializer(labels: labels)
        && !decl.hasThrowingInitializer(labels: labels)
        && !decl.hasAsyncInitializer(labels: labels)
      {
        return type
      }
    }
    // `T.someCase` or `T.someCase(...)`
    if let member = callee.as(MemberAccessExprSyntax.self), let base = member.base,
      let type = namedType(base, enclosingType: enclosingType, lookupContext: lookupContext),
      case .nominal(let nominal) = type,
      nominal.nominalTypeDecl.hasEnumCase(named: member.declName.baseName.text, called: call != nil)
    {
      return type
    }
    // `[a, b]`, when every element has the same type.
    if let array = expr.as(ArrayExprSyntax.self), let first = array.elements.first,
      let element = inferredType(
        of: first.expression,
        enclosingType: enclosingType,
        lookupContext: lookupContext,
        depth: depth + 1
      ),
      array.elements.dropFirst().allSatisfy({
        inferredType(of: $0.expression, enclosingType: enclosingType, lookupContext: lookupContext, depth: depth + 1)
          == element
      })
    {
      return knownTypes.arraySugar(element)
    }
    if call == nil, let member = expr.as(MemberAccessExprSyntax.self), let base = member.base {
      let name = member.declName.baseName.text
      // `T.property`, a static property of `T`.
      if let type = namedType(base, enclosingType: enclosingType, lookupContext: lookupContext) {
        return propertyType(name, isStatic: true, of: type, lookupContext: lookupContext, depth: depth)
      }
      // `value.property`, an instance property of the value's type.
      if let type = inferredType(of: base, enclosingType: enclosingType, lookupContext: lookupContext, depth: depth + 1) {
        return propertyType(name, isStatic: false, of: type, lookupContext: lookupContext, depth: depth)
      }
    }
    return nil
  }

  /// The type of a property declared in the body of `type`: its annotation, or the type its initial
  /// value decides. Properties declared in extensions aren't visible here.
  private static func propertyType(
    _ name: String,
    isStatic: Bool,
    of type: SwiftType,
    lookupContext: SwiftTypeLookupContext,
    depth: Int
  ) -> SwiftType? {
    guard case .nominal(let nominal) = type, nominal.nominalTypeDecl.kind != .protocol,
      let (variable, binding) = nominal.nominalTypeDecl.property(named: name, isStatic: isStatic)
    else {
      return nil
    }
    if let annotation = variable.typeAnnotation(of: binding)?.type {
      return concreteSelfType(annotation, enclosingType: type, lookupContext: lookupContext)
        ?? (try? SwiftType(annotation, lookupContext: lookupContext))
    }
    guard let initialValue = binding.initializer?.value else {
      return nil
    }
    return inferredType(of: initialValue, enclosingType: type, lookupContext: lookupContext, depth: depth + 1)
  }

  /// The non-generic nominal type an expression names: `Foo`, `A.B` or `Self`, looked up in the
  /// enclosing type first.
  ///
  /// Generic types and types nested in one are left out, because their generic arguments would have
  /// to be inferred: `Tank(fish: [1])` names `Tank`, but is a `Tank<Int>`.
  private static func namedType(
    _ expr: ExprSyntax,
    enclosingType: SwiftType?,
    lookupContext: SwiftTypeLookupContext
  ) -> SwiftType? {
    guard let type = anyNamedType(expr, enclosingType: enclosingType, lookupContext: lookupContext),
      case .nominal(let nominal) = type, !nominal.nominalTypeDecl.isInGenericContext
    else {
      return nil
    }
    return type
  }

  /// The nominal type an expression names: `Foo`, `A.B` or `Self`, looked up in the enclosing type first.
  private static func anyNamedType(
    _ expr: ExprSyntax,
    enclosingType: SwiftType?,
    lookupContext: SwiftTypeLookupContext
  ) -> SwiftType? {
    if case .nominal(let enclosing) = enclosingType, let reference = expr.as(DeclReferenceExprSyntax.self),
      reference.argumentNames == nil
    {
      if reference.baseName.tokenKind == .keyword(.Self) {
        return enclosing.nominalTypeDecl.kind == .protocol ? nil : enclosingType
      }
      var scope: SwiftNominalTypeDeclaration? = enclosing.nominalTypeDecl
      while let parent = scope {
        if let nested = lookupContext.symbolTable.lookupNestedType(reference.baseName.text, parent: parent) {
          return .nominal(SwiftNominalType(nominalTypeDecl: nested))
        }
        scope = parent.parent
      }
    }
    guard let typeSyntax = typeSyntax(naming: expr),
      let type = try? SwiftType(typeSyntax, lookupContext: lookupContext),
      case .nominal(let nominal) = type, !nominal.nominalTypeDecl.isUnresolvedTypePlaceholder
    else {
      return nil
    }
    return type
  }

  /// `Foo` or `A.B` written as an expression, as a type.
  private static func typeSyntax(naming expr: ExprSyntax) -> TypeSyntax? {
    if let reference = expr.as(DeclReferenceExprSyntax.self), reference.argumentNames == nil {
      return TypeSyntax(IdentifierTypeSyntax(name: reference.baseName.trimmed))
    }
    if let member = expr.as(MemberAccessExprSyntax.self), let base = member.base,
      member.declName.argumentNames == nil,
      let baseType = typeSyntax(naming: base)
    {
      return TypeSyntax(MemberTypeSyntax(baseType: baseType, name: member.declName.baseName.trimmed))
    }
    return nil
  }

  public init(
    _ varNode: VariableDeclSyntax,
    isSet: Bool,
    enclosingType: SwiftType?,
    lookupContext: SwiftTypeLookupContext
  ) throws {

    guard let binding = varNode.bindings.first, varNode.bindings.count == 1 else {
      throw SwiftFunctionTranslationError.multipleBindings(varNode)
    }
    try self.init(
      varNode,
      binding: binding,
      isSet: isSet,
      enclosingType: enclosingType,
      lookupContext: lookupContext
    )
  }

  /// Translates the accessor of one binding of a variable declaration, such
  /// as `b` in `var a: Int, b: String`.
  public init(
    _ varNode: VariableDeclSyntax,
    binding: PatternBindingSyntax,
    isSet: Bool,
    enclosingType: SwiftType?,
    lookupContext: SwiftTypeLookupContext
  ) throws {
    self.selfParameter = try Self.variableSelfParameter(
      for: DeclSyntax(varNode),
      enclosingType: enclosingType,
      isSet: isSet
    )

    let valueType: SwiftType
    if let varTypeNode = varNode.typeAnnotation(of: binding)?.type {
      valueType = try SwiftType(varTypeNode, lookupContext: lookupContext)
    } else if lookupContext.inferUnannotatedPropertyTypes, let initializer = binding.initializer?.value,
      let inferred = Self.inferredType(of: initializer, enclosingType: enclosingType, lookupContext: lookupContext)
    {
      valueType = inferred
    } else {
      throw SwiftFunctionTranslationError.missingTypeAnnotation(varNode)
    }

    var accessorEffects: AccessorEffects? = nil
    switch binding.accessorBlock?.accessors {
    case .getter(let getter):
      if let getter = getter.as(AccessorDeclSyntax.self) {
        accessorEffects = Self.translateEffectSpecifiers(from: getter, lookupContext: lookupContext)
      }
    case .accessors(let accessors):
      if let getter = accessors.first(where: { $0.accessorSpecifier.tokenKind == .keyword(.get) }) {
        accessorEffects = Self.translateEffectSpecifiers(from: getter, lookupContext: lookupContext)
      }
    default:
      break
    }

    self.effectSpecifiers = accessorEffects?.effectSpecifiers ?? []
    self.thrownTypedError = accessorEffects?.thrownTypedError

    if isSet {
      // A closure stored in a variable is always escaping, so its setter's `newValue` is too.
      var newValueType = valueType
      if case .function(var functionType) = valueType {
        functionType.isEscaping = true
        newValueType = .function(functionType)
      }
      self.parameters = [
        SwiftParameter(convention: .byValue, parameterName: "newValue", type: newValueType)
      ]
      self.result = .void
    } else {
      self.parameters = []
      self.result = .init(convention: .direct, type: valueType)
    }

    self.isNonisolated = varNode.modifiers.contains { $0.name.tokenKind == .keyword(.nonisolated) }
    self.genericParameters = []
    self.genericRequirements = []
    self.spellBareProtocolsAsExistentials()
  }

  public init(
    _ subscriptNode: SubscriptDeclSyntax,
    isSet: Bool,
    enclosingType: SwiftType?,
    lookupContext: SwiftTypeLookupContext
  ) throws {
    self.selfParameter = try Self.variableSelfParameter(
      for: DeclSyntax(subscriptNode),
      enclosingType: enclosingType,
      isSet: isSet
    )

    let valueType: SwiftType = try SwiftType(subscriptNode.returnClause.type, lookupContext: lookupContext)
    var nodeParameters = try subscriptNode.parameterClause.parameters.map { param -> SwiftParameter in
      var p = try SwiftParameter(param, lookupContext: lookupContext)
      // Subscript parameters have no external argument label by default. A
      // single-identifier subscript parameter `subscript(index: Int)` is
      // called as `obj[5]`, not `obj[index: 5]` — only the explicit
      // `subscript(label name: Int)` form (i.e. a `secondName` exists)
      // surfaces an external label. SwiftParameter.init treats single-
      // identifier params like function params (label == name); strip the
      // label here for the subscript-specific call shape.
      if param.secondName == nil {
        p.argumentLabel = nil
      }
      return p
    }

    var accessorEffects: AccessorEffects? = nil
    switch subscriptNode.accessorBlock?.accessors {
    case .getter(let getter):
      if let getter = getter.as(AccessorDeclSyntax.self) {
        accessorEffects = Self.translateEffectSpecifiers(from: getter, lookupContext: lookupContext)
      }
    case .accessors(let accessors):
      if let getter = accessors.first(where: { $0.accessorSpecifier.tokenKind == .keyword(.get) }) {
        accessorEffects = Self.translateEffectSpecifiers(from: getter, lookupContext: lookupContext)
      }
    default:
      break
    }

    self.effectSpecifiers = accessorEffects?.effectSpecifiers ?? []
    self.thrownTypedError = accessorEffects?.thrownTypedError

    if isSet {
      nodeParameters.append(SwiftParameter(convention: .byValue, parameterName: "newValue", type: valueType))
      self.result = .void
    } else {
      self.result = .init(convention: .direct, type: valueType)
    }

    self.parameters = nodeParameters
    self.genericParameters = []
    self.genericRequirements = []
    self.spellBareProtocolsAsExistentials()
  }

  /// A bare protocol in a parameter or result type is an existential (`any P`), not a concrete type.
  private mutating func spellBareProtocolsAsExistentials() {
    for index in parameters.indices {
      parameters[index].type = parameters[index].type.existentialForBareProtocols
    }
    result.type = result.type.existentialForBareProtocols
  }

  struct AccessorEffects {
    var effectSpecifiers: [SwiftEffectSpecifier] = []
    var thrownTypedError: SwiftType? = nil
  }

  private static func translateEffectSpecifiers(
    from decl: AccessorDeclSyntax,
    lookupContext: SwiftTypeLookupContext
  ) -> AccessorEffects {
    var effectSpecifiers = [SwiftEffectSpecifier]()
    if decl.effectSpecifiers?.throwsClause != nil {
      effectSpecifiers.append(.throws)
    }
    if decl.effectSpecifiers?.asyncSpecifier != nil {
      effectSpecifiers.append(.async)
    }

    let thrownTypedError = SwiftType.thrownTypedError(
      from: decl.effectSpecifiers?.throwsClause,
      lookupContext: lookupContext
    )

    return AccessorEffects(effectSpecifiers: effectSpecifiers, thrownTypedError: thrownTypedError)
  }

  private static func variableSelfParameter(
    for decl: DeclSyntax,
    enclosingType: SwiftType?,
    isSet: Bool
  ) throws -> SwiftSelfParameter? {
    let modifiers: DeclModifierListSyntax? =
      switch decl.as(DeclSyntaxEnum.self) {
      case .variableDecl(let varDecl): varDecl.modifiers
      case .subscriptDecl(let subscriptDecl): subscriptDecl.modifiers
      default: nil
      }

    guard let modifiers else {
      return nil
    }

    // If this is a member of a type, so we will have a self parameter. Figure out the
    // type and convention for the self parameter.
    if let enclosingType {
      var isStatic = false
      var isClass = false
      for modifier in modifiers {
        switch modifier.name.tokenKind {
        case .keyword(.static): isStatic = true
        case .keyword(.class): isClass = true
        default: break
        }
      }

      if isStatic {
        return .staticMethod(enclosingType)
      } else if isClass {
        return .classMethod(enclosingType)
      } else {
        return .instance(
          convention: isSet && !enclosingType.isReferenceType ? .inout : .byValue,
          swiftType: enclosingType
        )
      }
    } else {
      return nil
    }
  }
}

extension VariableDeclSyntax {
  /// The type annotation that applies to `binding`.
  ///
  /// A binding without an annotation or an initial value takes the annotation
  /// of the next binding, as `a` does in `var a, b: Int`.
  public func typeAnnotation(of binding: PatternBindingSyntax) -> TypeAnnotationSyntax? {
    guard let index = bindings.firstIndex(where: { $0.id == binding.id }) else {
      return binding.typeAnnotation
    }
    for candidate in bindings[index...] {
      if let typeAnnotation = candidate.typeAnnotation {
        return typeAnnotation
      }
      if candidate.initializer != nil || candidate.accessorBlock != nil {
        return nil
      }
    }
    return nil
  }

  /// Determine what operations (i.e. get and/or set) supported in this `VariableDeclSyntax`
  ///
  /// - Parameters:
  ///   - binding: the pattern binding in this declaration.
  ///   - minimumAccessLevel: the minimum access level being extracted
  public func supportedAccessorKinds(
    binding: PatternBindingSyntax,
    minimumAccessLevel: AccessLevelMode
  ) -> AccessorBlockSyntax.SupportedAccessorKinds {
    if self.bindingSpecifier.tokenKind == .keyword(.let) {
      return [.get]
    }

    // Account for private(set) and similar modifiers.
    for modifier in self.modifiers where modifier.detail?.detail.text == "set" {
      if !minimumAccessLevel.matches(modifier) {
        return [.get]
      }
    }

    if let accessorBlock = binding.accessorBlock {
      return accessorBlock.supportedAccessorKinds()
    }

    return [.get, .set]
  }
}

extension AccessorBlockSyntax {
  public struct SupportedAccessorKinds: OptionSet {
    public var rawValue: UInt8

    public init(rawValue: UInt8) {
      self.rawValue = rawValue
    }

    public static var get: Self = .init(rawValue: 1 << 0)
    public static var set: Self = .init(rawValue: 1 << 1)
  }

  /// Determine what operations (i.e. get and/or set) supported in this `AccessorBlockSyntax`
  public func supportedAccessorKinds() -> SupportedAccessorKinds {
    switch self.accessors {
    case .getter:
      return [.get]
    case .accessors(let accessors):
      for accessor in accessors {
        switch accessor.accessorSpecifier.tokenKind {
        // Existence of any write accessor or observer implies this supports read/write.
        case .keyword(.set), .keyword(._modify), .keyword(.unsafeMutableAddress),
          .keyword(.willSet), .keyword(.didSet):
          return [.get, .set]
        default: // Ignore willSet/didSet and unknown accessors.
          break
        }
      }
      return [.get]
    }
  }
}

public enum SwiftFunctionTranslationError: Error {
  case `throws`(ThrowsClauseSyntax)
  case async(TokenSyntax)
  case missingEnclosingType(InitializerDeclSyntax)
  case failableInitializer(InitializerDeclSyntax)
  case multipleBindings(VariableDeclSyntax)
  case missingTypeAnnotation(VariableDeclSyntax)
  case unsupportedAccessor(AccessorDeclSyntax)
  case genericParameterSpecifier(GenericParameterSyntax)
  case expressionInGenericRequirement(GenericRequirementSyntax)
  case layoutRequirement(GenericRequirementSyntax)
}

extension SwiftFunctionTranslationError: CustomStringConvertible {
  /// A one-line, human readable reason that quotes the offending source in backticks,
  /// so warnings are debuggable without dumping the syntax tree payload.
  public var description: String {
    switch self {
    case .throws(let node):
      "the `\(Self.snippet(node))` clause is not supported"
    case .async(let node):
      "`\(Self.snippet(node))` declarations are not supported"
    case .missingEnclosingType(let node):
      "the initializer `\(Self.summary(of: node))` is not declared inside a type, so there is no type to construct"
    case .failableInitializer(let node):
      "the failable initializer `\(Self.summary(of: node))` is not supported"
    case .multipleBindings(let node):
      "the declaration `\(Self.snippet(node))` declares multiple bindings at once, which is not supported"
    case .missingTypeAnnotation(let node):
      "the property `\(Self.snippet(node))` has no type annotation, and its type could not be inferred from the initial value"
    case .unsupportedAccessor(let node):
      "the `\(Self.snippet(node.accessorSpecifier))` accessor is not supported"
    case .genericParameterSpecifier(let node):
      "the generic parameter `\(Self.snippet(node))` uses a specifier that is not supported"
    case .expressionInGenericRequirement(let node):
      "the generic requirement `\(Self.snippet(node))` contains an expression where a type was expected"
    case .layoutRequirement(let node):
      "the layout requirement `\(Self.snippet(node))` is not supported"
    }
  }

  /// `init(a:b:)` or `init?(a:b:)`.
  private static func summary(of node: InitializerDeclSyntax) -> String {
    let labels = node.signature.parameterClause.parameters.map { "\($0.firstName.text):" }.joined()
    return "init\(node.optionalMark?.text ?? "")(\(labels))"
  }

  /// The node's source text collapsed to one line and truncated.
  private static func snippet(_ node: some SyntaxProtocol) -> String {
    let text = node.trimmedDescription.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return text.count > 100 ? text.prefix(97) + "..." : text
  }
}

extension SwiftNominalTypeDeclaration {
  /// Whether this type, or a type it's nested in, is generic.
  fileprivate var isInGenericContext: Bool {
    isGeneric || (parent?.isInGenericContext ?? false)
  }

  /// Whether `name` is a case of this enum that produces a value of the enum where it's written: a case
  /// with associated values when it's called, `Style.custom(2)`, and a case without when it isn't,
  /// `Style.linear`. A case with associated values that isn't called, `Style.custom`, is a function.
  fileprivate func hasEnumCase(named name: String, called: Bool) -> Bool {
    kind == .enum
      && syntax.memberBlock.members.contains { member in
        member.decl.as(EnumCaseDeclSyntax.self)?.elements.contains {
          $0.name.text == name && ($0.parameterClause != nil) == called
        } ?? false
      }
  }

  /// The property `name` declared in this type's body, static or not.
  fileprivate func property(named name: String, isStatic: Bool) -> (VariableDeclSyntax, PatternBindingSyntax)? {
    for member in syntax.memberBlock.members {
      guard let variable = member.decl.as(VariableDeclSyntax.self),
        variable.modifiers.contains(where: {
          $0.name.tokenKind == .keyword(.static) || $0.name.tokenKind == .keyword(.class)
        }) == isStatic
      else {
        continue
      }
      if let binding = variable.bindings.first(where: {
        $0.pattern.as(IdentifierPatternSyntax.self)?.identifier.text == name
      }) {
        return (variable, binding)
      }
    }
    return nil
  }

  /// Whether a call with these argument labels calls an initializer of this type: one declared in its
  /// body, or the implicit memberwise initializer of a struct without declared initializers, when every
  /// label names one of its stored properties.
  ///
  /// Initializers declared in extensions aren't visible here. That's why the memberwise case checks
  /// the labels: `Gauge(reading:)` may be an `init?(reading:)` declared in an extension.
  fileprivate func hasInitializer(labels: [String]) -> Bool {
    if !syntax.memberBlock.members.contains(where: { $0.decl.is(InitializerDeclSyntax.self) }) {
      return kind == .struct && Set(labels).isSubset(of: storedInstancePropertyNames)
    }
    return !declaredInitializers(labels: labels).isEmpty
  }

  /// Whether a call with these argument labels may call a failable initializer, `init?` or `init!`.
  fileprivate func hasFailableInitializer(labels: [String]) -> Bool {
    declaredInitializers(labels: labels).contains { $0.optionalMark != nil }
  }

  /// Whether a call with these argument labels may call a `throws` initializer.
  fileprivate func hasThrowingInitializer(labels: [String]) -> Bool {
    declaredInitializers(labels: labels).contains { $0.signature.effectSpecifiers?.throwsClause != nil }
  }

  /// Whether a call with these argument labels may call an `async` initializer.
  fileprivate func hasAsyncInitializer(labels: [String]) -> Bool {
    declaredInitializers(labels: labels).contains { $0.signature.effectSpecifiers?.asyncSpecifier != nil }
  }

  /// The initializers declared in this type's body that a call with these argument labels may call.
  private func declaredInitializers(labels: [String]) -> [InitializerDeclSyntax] {
    syntax.memberBlock.members
      .compactMap { $0.decl.as(InitializerDeclSyntax.self) }
      .filter { callableLabelLists(of: $0.signature.parameterClause.parameters).contains(labels) }
  }

  /// The names of the stored instance properties declared in this type's body, which are the labels
  /// of a struct's memberwise initializer.
  private var storedInstancePropertyNames: Set<String> {
    var names: Set<String> = []
    for member in syntax.memberBlock.members {
      guard let variable = member.decl.as(VariableDeclSyntax.self),
        !variable.modifiers.contains(where: { $0.name.tokenKind == .keyword(.static) || $0.name.tokenKind == .keyword(.class) })
      else {
        continue
      }
      for binding in variable.bindings {
        guard let name = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text else {
          continue
        }
        switch binding.accessorBlock?.accessors {
        case nil:
          names.insert(name)
        case .getter:
          continue
        case .accessors(let accessors):
          // Only observers (`willSet`, `didSet`) keep a property stored.
          if accessors.allSatisfy({ [.keyword(.willSet), .keyword(.didSet)].contains($0.accessorSpecifier.tokenKind) }) {
            names.insert(name)
          }
        }
      }
    }
    return names
  }
}

/// The argument label lists a call can use: a parameter with a default value may be left out.
private func callableLabelLists(of parameters: FunctionParameterListSyntax) -> Set<[String]> {
  var lists: Set<[String]> = [[]]
  for parameter in parameters {
    let label = parameter.firstName.tokenKind == .wildcard ? "_" : parameter.firstName.text
    let withParameter = Set(lists.map { $0 + [label] })
    lists = parameter.defaultValue == nil ? withParameter : lists.union(withParameter)
  }
  return lists
}
