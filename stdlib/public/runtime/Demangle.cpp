//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2014 - 2017 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

#include "Private.h"
#include "swift/ABI/TypeIdentity.h"
#include "swift/Basic/Range.h"
#include "swift/Demangling/TypeDecoder.h"
#include "swift/Runtime/Metadata.h"
#include "swift/Runtime/Portability.h"
#include "swift/Strings.h"

#include <algorithm>
#include <array>
#include <deque>
#include <atomic>
#include <memory>
#include <vector>
#include <inttypes.h>

#if SWIFT_OBJC_INTEROP
#include <objc/runtime.h>
#endif

#ifdef _WIN32
// We'll probably want dbghelp.h here
#else
#include <cxxabi.h>
#endif

using namespace swift;

Demangle::NodePointer
swift::_buildDemanglingForContext(const ContextDescriptor *context,
                                  llvm::ArrayRef<NodePointer> demangledGenerics,
                                  Demangle::Demangler &Dem) {
  unsigned usedDemangledGenerics = 0;
  NodePointer node = nullptr;

  // Walk up the context tree.
  llvm::SmallVector<const ContextDescriptor *, 8> descriptorPath;
  {
    const ContextDescriptor *parent = context;
    while (parent) {
      descriptorPath.push_back(parent);
      parent = parent->Parent;
    }
  }

  auto getGenericArgsTypeListForContext =
    [&](const ContextDescriptor *context) -> NodePointer {
      if (demangledGenerics.empty())
        return nullptr;

      if (context->getKind() == ContextDescriptorKind::Anonymous)
        return nullptr;
      
      auto generics = context->getGenericContext();
      if (!generics)
        return nullptr;
      
      auto numParams = generics->getGenericContextHeader().NumParams;
      if (numParams <= usedDemangledGenerics)
        return nullptr;
      
      auto genericArgsList = Dem.createNode(Node::Kind::TypeList);
      for (unsigned e = generics->getGenericContextHeader().NumParams;
           usedDemangledGenerics < e;
           ++usedDemangledGenerics) {
        genericArgsList->addChild(demangledGenerics[usedDemangledGenerics],
                                  Dem);
      }
      return genericArgsList;
    };
  
  for (auto component : llvm::reverse(descriptorPath)) {
    switch (auto kind = component->getKind()) {
    case ContextDescriptorKind::Module: {
      assert(node == nullptr && "module should be top level");
      auto name = llvm::cast<ModuleContextDescriptor>(component)->Name.get();
      node = Dem.createNode(Node::Kind::Module, name);
      break;
    }
    
    case ContextDescriptorKind::Extension: {
      auto extension = llvm::cast<ExtensionContextDescriptor>(component);
      // Demangle the extension self type.
      auto selfType = Dem.demangleType(extension->getMangledExtendedContext(),
                                       ResolveToDemanglingForContext(Dem));
      if (selfType->getKind() == Node::Kind::Type)
        selfType = selfType->getChild(0);
      
      // Substitute in the generic arguments.
      auto genericArgsList = getGenericArgsTypeListForContext(component);
      
      if (selfType->getKind() == Node::Kind::BoundGenericEnum
          || selfType->getKind() == Node::Kind::BoundGenericStructure
          || selfType->getKind() == Node::Kind::BoundGenericClass
          || selfType->getKind() == Node::Kind::BoundGenericOtherNominalType) {
        if (genericArgsList) {
          auto substSelfType = Dem.createNode(selfType->getKind());
          substSelfType->addChild(selfType->getChild(0), Dem);
          substSelfType->addChild(genericArgsList, Dem);
          selfType = substSelfType;
        } else {
          // TODO: Use the unsubstituted type if we can't handle the
          // substitutions yet.
          selfType = selfType->getChild(0)->getChild(0);
        }
      }
      
      auto extNode = Dem.createNode(Node::Kind::Extension);
      extNode->addChild(node, Dem);
      extNode->addChild(selfType, Dem);
      
      // TODO: Turn the generic signature into a demangling as the third
      // generic argument.
      
      node = extNode;
      break;
    }

    case ContextDescriptorKind::Protocol: {
      auto protocol = llvm::cast<ProtocolDescriptor>(component);
      auto name = protocol->Name.get();

      auto protocolNode = Dem.createNode(Node::Kind::Protocol);
      protocolNode->addChild(node, Dem);
      auto nameNode = Dem.createNode(Node::Kind::Identifier, name);
      protocolNode->addChild(nameNode, Dem);

      node = protocolNode;
      break;
    }

    default:
      // Form a type context demangling for type contexts.
      if (auto type = llvm::dyn_cast<TypeContextDescriptor>(component)) {
        auto identity = ParsedTypeIdentity::parse(type);

        Node::Kind nodeKind;
        Node::Kind genericNodeKind;
        switch (kind) {
        case ContextDescriptorKind::Class:
          nodeKind = Node::Kind::Class;
          genericNodeKind = Node::Kind::BoundGenericClass;
          break;
        case ContextDescriptorKind::Struct:
          nodeKind = Node::Kind::Structure;
          genericNodeKind = Node::Kind::BoundGenericStructure;
          break;
        case ContextDescriptorKind::Enum:
          nodeKind = Node::Kind::Enum;
          genericNodeKind = Node::Kind::BoundGenericEnum;
          break;
        default:
          // We don't know about this kind of type. Use an "other type" mangling
          // for it.
          nodeKind = Node::Kind::OtherNominalType;
          genericNodeKind = Node::Kind::BoundGenericOtherNominalType;
          break;
        }
        
        // Override the node kind if this is a Clang-imported type so we give it
        // a stable mangling.
        if (identity.isCTypedef()) {
          nodeKind = Node::Kind::TypeAlias;
        } else if (nodeKind != Node::Kind::Structure &&
                   _isCImportedTagType(type, identity)) {
          nodeKind = Node::Kind::Structure;
        }
        
        auto typeNode = Dem.createNode(nodeKind);
        typeNode->addChild(node, Dem);
        auto nameNode = Dem.createNode(Node::Kind::Identifier,
                                       identity.getABIName());
        if (identity.isAnyRelatedEntity()) {
          auto kindNode = Dem.createNode(Node::Kind::Identifier,
                                     identity.getRelatedEntityName());
          auto relatedName = Dem.createNode(Node::Kind::RelatedEntityDeclName);
          relatedName->addChild(kindNode, Dem);
          relatedName->addChild(nameNode, Dem);
          nameNode = relatedName;
        }
        typeNode->addChild(nameNode, Dem);
        node = typeNode;
        
        // Apply generic arguments if the context is generic.
        if (auto genericArgsList = getGenericArgsTypeListForContext(component)){
          auto unspecializedType = Dem.createNode(Node::Kind::Type);
          unspecializedType->addChild(node, Dem);

          auto genericNode = Dem.createNode(genericNodeKind);
          genericNode->addChild(unspecializedType, Dem);
          genericNode->addChild(genericArgsList, Dem);
          node = genericNode;
        }
        
        break;
      }

      // This runtime doesn't understand this context, or it's a context with
      // no richer runtime information available about it (such as an anonymous
      // context). Use an unstable mangling to represent the context by its
      // pointer identity.
      char addressBuf[sizeof(void*) * 2 + 1 + 1];
      snprintf(addressBuf, sizeof(addressBuf), "$%" PRIxPTR, (uintptr_t)component);
      
      auto anonNode = Dem.createNode(Node::Kind::AnonymousContext);
      CharVector addressStr;
      addressStr.append(addressBuf, Dem);
      auto name = Dem.createNode(Node::Kind::Identifier, addressStr);
      anonNode->addChild(name, Dem);
      anonNode->addChild(node, Dem);
      
      // Collect generic arguments if the context is generic.
      auto genericArgsList = getGenericArgsTypeListForContext(component);
      if (!genericArgsList)
        genericArgsList = Dem.createNode(Node::Kind::TypeList);
      anonNode->addChild(genericArgsList, Dem);
      
      node = anonNode;
      
      break;
    }
  }
  
  // Wrap the final result in a top-level Type node.
  auto top = Dem.createNode(Node::Kind::Type);
  top->addChild(node, Dem);
  return top;
}

// FIXME: This stuff should be merged with the existing logic in
// include/swift/RemoteInspection/TypeRefBuilder.h as part of the rewrite
// to change stdlib reflection over to using remote mirrors.

Demangle::NodePointer
swift::_swift_buildDemanglingForMetadata(const Metadata *type,
                                         Demangle::Demangler &Dem);

static Demangle::NodePointer
_buildDemanglerForBuiltinType(const Metadata *type, Demangle::Demangler &Dem) {
#define BUILTIN_TYPE(Symbol, Name) \
  if (type == &METADATA_SYM(Symbol).base) \
    return Dem.createNode(Node::Kind::BuiltinTypeName, Name);
#if !SWIFT_STDLIB_ENABLE_VECTOR_TYPES
#define BUILTIN_VECTOR_TYPE(ElementSymbol, ElementName, Width)
#endif
#include "swift/Runtime/BuiltinTypes.def"
  return nullptr;
}

// Build a demangled type tree for a type pack.
static Demangle::NodePointer
_buildDemanglingForMetadataPack(MetadataPackPointer pack, size_t count,
                                Demangle::Demangler &Dem) {
  using namespace Demangle;

  auto node = Dem.createNode(Node::Kind::Pack);

  for (size_t i = 0; i < count; ++i) {
    auto elt = _swift_buildDemanglingForMetadata(pack.getElements()[i], Dem);
    if (elt == nullptr)
      return nullptr;

    node->addChild(elt, Dem);
  }

  return node;
}

static Demangle::NodePointer
_buildDemanglingForValue(intptr_t value, GenericValueDescriptor valueDescriptor,
                         Demangle::Demangler &Dem) {
  switch (valueDescriptor.Type) {
  case GenericValueType::Int: {
    if (value < 0) {
      return Dem.createNode(Node::Kind::NegativeInteger, value);
    }

    return Dem.createNode(Node::Kind::Integer, value);
  }
  }
}

/// Build an array of demangling trees for each generic argument to the given
/// generic type context descriptor.
///
/// Note:
/// - The input array has an entry for those generic parameter descriptors which
///   are key arguments only.
/// - The output array has an entry for each generic parameter descriptor,
///   whether or not it is a key argument.
///
/// The generic parameters which are not key arguments were made non-canonical
/// by constraining them to a concrete type or another generic parameter.
///
/// We figure out their type by looking at the same-type requirements of the
/// generic context. We demangle their type from the requirement, using the
/// generic arguments area as the substitution map; this gives us the metadata
/// for their argument. Then we convert the metadata to a mangling.
///
/// The output array is flat; the generic parameters of each depth are
/// concatenated together.
static bool _buildDemanglingForGenericArgs(
    const TypeContextDescriptor *description,
    const Metadata *const *genericArgs,
    llvm::SmallVectorImpl<NodePointer> &demangledGenerics,
    Demangle::Demangler &Dem) {
  auto generics = description->getGenericContext();
  if (!generics)
    return true;

  auto packHeader = generics->getGenericPackShapeHeader();
  auto packDescriptors = generics->getGenericPackShapeDescriptors();

  llvm::SmallVector<MetadataPackOrValue> allGenericArgs;

  auto numKeyArgs = 0;
  for (auto param : generics->getGenericParams()) {
    if (param.hasKeyArgument()) {
      numKeyArgs += 1;
    }
  }

  // _gatherWrittenGenericParameters expects to immediately read key generic
  // arguments, so skip past the shape classes if we have any.
  auto nonShapeClassGenericArgs = genericArgs + packHeader.NumShapeClasses;

  llvm::ArrayRef<const void *> genericArgsRef(
      reinterpret_cast<const void * const *>(nonShapeClassGenericArgs), numKeyArgs);

  if (!_gatherWrittenGenericParameters(description, genericArgsRef,
                                       allGenericArgs, Dem)) {
    return false;
  }

  auto argIndex = 0;
  auto packIndex = 0;

  for (auto param : generics->getGenericParams()) {
    auto genericArg = allGenericArgs[argIndex];

    switch (param.getKind()) {
    case GenericParamKind::Type: {
      auto metadata = genericArg.getMetadata();
      auto genericArgDemangling =
        _swift_buildDemanglingForMetadata(metadata, Dem);

      if (!genericArgDemangling) {
        return false;
      }

      demangledGenerics.push_back(genericArgDemangling);
      break;
    }

    case GenericParamKind::TypePack: {
      auto packDescriptor = packDescriptors[packIndex];
      assert(packDescriptor.Kind == GenericPackKind::Metadata);
      assert(packDescriptor.ShapeClass < packHeader.NumShapeClasses);

      // Arg index is not interested in the shape classes, but the pack
      // descriptor's index is in terms of the shape classes.
      assert(packDescriptor.Index == argIndex + packHeader.NumShapeClasses);

      MetadataPackPointer pack(genericArg.getMetadataPack());
      size_t count = reinterpret_cast<size_t>(genericArgs[packDescriptor.ShapeClass]);

      auto genericArgDemangling = _buildDemanglingForMetadataPack(pack, count, Dem);
      if (genericArgDemangling == nullptr)
        return false;

      demangledGenerics.push_back(genericArgDemangling);
      packIndex += 1;
      break;
    }

    case GenericParamKind::Value: {
      // FIXME: We really want to get the specific value descriptor when
      // building a demangling, but when all value parameters become non-key
      // we lose the value header. May need to do extra work to walk up parents
      // and find this parameter's specific value descriptor.

      auto valueDescriptor = GenericValueDescriptor{GenericValueType::Int};
      auto value = genericArg.getValue();
      auto genericArgDemangling = _buildDemanglingForValue(value,
                                                           valueDescriptor,
                                                           Dem);

      if (!genericArgDemangling)
        return false;

      demangledGenerics.push_back(genericArgDemangling);
      break;
    }

    default:
      // We don't know about this kind of parameter.
      return false;
    }

    argIndex += 1;
  }

  return true;
}

/// Build a demangled type tree for a nominal type.
static Demangle::NodePointer
_buildDemanglingForNominalType(const Metadata *type, Demangle::Demangler &Dem) {
  using namespace Demangle;

  // Get the context descriptor from the type metadata.
  const TypeContextDescriptor *description;

  switch (type->getKind()) {
  case MetadataKind::Class: {
    auto classType = static_cast<const ClassMetadata *>(type);

    if (!classType->isTypeMetadata()) {
      return nullptr;
    }

#if SWIFT_OBJC_INTEROP
    // Peek through artificial subclasses.
    while (classType->isArtificialSubclass())
      classType = classType->Superclass;
#endif
    description = classType->getDescription();
    break;
  }
  case MetadataKind::Enum:
  case MetadataKind::Optional: {
    auto enumType = static_cast<const EnumMetadata *>(type);
    description = enumType->Description;
    break;
  }
  case MetadataKind::Struct: {
    auto structType = static_cast<const StructMetadata *>(type);
    description = structType->Description;
    break;
  }
  case MetadataKind::ForeignClass: {
    auto foreignType = static_cast<const ForeignClassMetadata *>(type);
    description = foreignType->Description;
    break;
  }
  case MetadataKind::ForeignReferenceType: {
    auto foreignType = static_cast<const ForeignReferenceTypeMetadata *>(type);
    description = foreignType->Description;
    break;
  }
  default:
    return nullptr;
  }

  llvm::SmallVector<NodePointer, 8> demangledGenerics;
  if (description->isGeneric()) {
    auto genericArgs = description->getGenericArguments(type);
    // Gather the complete set of generic arguments that must be written to
    // form this type.
    if (!_buildDemanglingForGenericArgs(description, genericArgs,
                                        demangledGenerics, Dem))
      return nullptr;
  }

  return _buildDemanglingForContext(description, demangledGenerics, Dem);
}

static Demangle::NodePointer
_replaceGeneralizationArg(Demangle::NodePointer type,
                          SubstGenericParametersFromMetadata substitutions,
                          Demangle::Demangler &Dem) {
  assert(type->getKind() == Node::Kind::Type);
  auto genericParam = type->getChild(0);

  if (genericParam->getKind() != Node::Kind::DependentGenericParamType)
    return type;

  auto depth = genericParam->getChild(0)->getIndex();
  auto index = genericParam->getChild(1)->getIndex();

  auto arg = substitutions.getMetadata(depth, index);
  assert(arg.isMetadata());
  return _swift_buildDemanglingForMetadata(arg.getMetadata(), Dem);
}

static Demangle::NodePointer
_buildDemanglingForExtendedExistential(const Metadata *type,
                                       Demangle::Demangler &Dem) {
  auto ee = cast<ExtendedExistentialTypeMetadata>(type);

  auto demangledExistential = Dem.demangleType(ee->Shape->ExistentialType.get(),
                                               ResolveToDemanglingForContext(Dem));

  if (!ee->Shape->hasGeneralizationSignature())
    return demangledExistential;

  SubstGenericParametersFromMetadata substitutions(ee->Shape,
                                              ee->getGeneralizationArguments());

  // Dig out the requirement list.
  auto constrainedExistential = demangledExistential;
  while (constrainedExistential->getKind() == Node::Kind::Type
         || constrainedExistential->getKind() == Node::Kind::ExistentialMetatype)
    constrainedExistential = constrainedExistential->getFirstChild();
  assert(constrainedExistential->getKind() == Node::Kind::ConstrainedExistential);
  auto reqList = constrainedExistential->getChild(1);
  assert(reqList->getKind() == Node::Kind::ConstrainedExistentialRequirementList);

  auto newReqList = Dem.createNode(Node::Kind::ConstrainedExistentialRequirementList);

  for (auto req : *reqList) {
    // Currently, the only requirements that can create generalization arguments
    // are same types.
    if (req->getKind() != Node::Kind::DependentGenericSameTypeRequirement) {
      newReqList->addChild(req, Dem);
      continue;
    }

    auto lhs = _replaceGeneralizationArg(req->getChild(0), substitutions, Dem);
    auto rhs = _replaceGeneralizationArg(req->getChild(1), substitutions, Dem);

    auto newReq = Dem.createNode(Node::Kind::DependentGenericSameTypeRequirement);
    newReq->addChild(lhs, Dem);
    newReq->addChild(rhs, Dem);

    newReqList->addChild(newReq, Dem);
  }

  constrainedExistential->replaceChild(1, newReqList);

  return demangledExistential;
}

// Build a demangled type tree for a type.
//
// FIXME: This should use MetadataReader.h.
Demangle::NodePointer
swift::_swift_buildDemanglingForMetadata(const Metadata *type,
                                         Demangle::Demangler &Dem) {
  using namespace Demangle;

  switch (type->getKind()) {
  case MetadataKind::Class:
  case MetadataKind::Enum:
  case MetadataKind::Optional:
  case MetadataKind::Struct:
  case MetadataKind::ForeignClass:
  case MetadataKind::ForeignReferenceType:
    return _buildDemanglingForNominalType(type, Dem);
  case MetadataKind::ObjCClassWrapper: {
#if SWIFT_OBJC_INTEROP
    auto objcWrapper = static_cast<const ObjCClassWrapperMetadata *>(type);
    const char *className = class_getName(objcWrapper->getObjCClassObject());
    
    auto module = Dem.createNode(Node::Kind::Module, MANGLING_MODULE_OBJC);
    auto node = Dem.createNode(Node::Kind::Class);
    node->addChild(module, Dem);
    node->addChild(Dem.createNode(Node::Kind::Identifier,
                                       llvm::StringRef(className)), Dem);
    
    return node;
#else
    assert(false && "no ObjC interop");
    return nullptr;
#endif
  }
  case MetadataKind::Existential: {
    auto exis = static_cast<const ExistentialTypeMetadata *>(type);
    auto protocols = exis->getProtocols();

    auto type_list = Dem.createNode(Node::Kind::TypeList);
    auto proto_list = Dem.createNode(Node::Kind::ProtocolList);
    proto_list->addChild(type_list, Dem);

    // The protocol descriptors should be pre-sorted since the compiler will
    // only ever make a swift_getExistentialTypeMetadata invocation using
    // its canonical ordering of protocols.

    for (auto protocol : protocols) {
#if SWIFT_OBJC_INTEROP
      if (protocol.isObjC()) {
        // The protocol name is mangled as a type symbol, with the _Tt prefix.
        StringRef ProtoName(protocol.getName());
        NodePointer protocolNode = Dem.demangleSymbol(ProtoName);

        // ObjC protocol names aren't mangled.
        if (!protocolNode) {
          auto module = Dem.createNode(Node::Kind::Module,
                                            MANGLING_MODULE_OBJC);
          auto node = Dem.createNode(Node::Kind::Protocol);
          node->addChild(module, Dem);
          node->addChild(Dem.createNode(Node::Kind::Identifier, ProtoName),
                         Dem);
          auto typeNode = Dem.createNode(Node::Kind::Type);
          typeNode->addChild(node, Dem);
          type_list->addChild(typeNode, Dem);
          continue;
        }

        // Dig out the protocol node.
        // Global -> (Protocol|TypeMangling)
        protocolNode = protocolNode->getChild(0);
        if (protocolNode->getKind() == Node::Kind::TypeMangling) {
          protocolNode = protocolNode->getChild(0); // TypeMangling -> Type
          protocolNode = protocolNode->getChild(0); // Type -> ProtocolList
          protocolNode = protocolNode->getChild(0); // ProtocolList -> TypeList
          protocolNode = protocolNode->getChild(0); // TypeList -> Type

          assert(protocolNode->getKind() == Node::Kind::Type);
          assert(protocolNode->getChild(0)->getKind() == Node::Kind::Protocol);
        } else {
          assert(protocolNode->getKind() == Node::Kind::Protocol);
        }

        type_list->addChild(protocolNode, Dem);
        continue;
      }
#endif

      auto protocolNode =
          _buildDemanglingForContext(protocol.getSwiftProtocol(), {}, Dem);
      if (!protocolNode)
        return nullptr;

      type_list->addChild(protocolNode, Dem);
    }

    if (auto superclass = exis->getSuperclassConstraint()) {
      // If there is a superclass constraint, we mangle it specially.
      auto result = Dem.createNode(Node::Kind::ProtocolListWithClass);
      auto superclassNode = _swift_buildDemanglingForMetadata(superclass, Dem);
      if (!superclassNode)
        return nullptr;

      result->addChild(proto_list, Dem);
      result->addChild(superclassNode, Dem);
      return result;
    }

    if (exis->isClassBounded()) {
      // Check if the class constraint is implied by any of our
      // protocols.
      bool requiresClassImplicit = false;

      for (auto protocol : protocols) {
        if (protocol.getClassConstraint() == ProtocolClassConstraint::Class)
          requiresClassImplicit = true;
      }

      // If it was implied, we don't do anything special.
      if (requiresClassImplicit)
        return proto_list;

      // If the existential type has an explicit AnyObject constraint,
      // we must mangle it as such.
      auto result = Dem.createNode(Node::Kind::ProtocolListWithAnyObject);
      result->addChild(proto_list, Dem);
      return result;
    }

    // Just a simple composition of protocols.
    return proto_list;
  }
  case MetadataKind::ExtendedExistential: {
    return _buildDemanglingForExtendedExistential(type, Dem);
  }
  case MetadataKind::ExistentialMetatype: {
    auto metatype = static_cast<const ExistentialMetatypeMetadata *>(type);
    auto instance = _swift_buildDemanglingForMetadata(metatype->InstanceType,
                                                      Dem);
    if (!instance)
      return nullptr;
    auto node = Dem.createNode(Node::Kind::ExistentialMetatype);
    node->addChild(instance, Dem);
    return node;
  }
  case MetadataKind::Function: {
    auto func = static_cast<const FunctionTypeMetadata *>(type);

    Node::Kind kind;
    switch (func->getConvention()) {
    case FunctionMetadataConvention::Swift:
      if (!func->isEscaping())
        kind = Node::Kind::NoEscapeFunctionType;
      else if (func->hasExtendedFlags())
        kind = getEscapingSwiftFunctionNodeKind(
            func->getExtendedFlags().getExecutionSemantics());
      else
        kind = Node::Kind::FunctionType;
      break;
    case FunctionMetadataConvention::Block:
      kind = Node::Kind::ObjCBlock;
      break;
    case FunctionMetadataConvention::CFunctionPointer:
      kind = Node::Kind::CFunctionPointer;
      break;
    case FunctionMetadataConvention::Thin:
      kind = Node::Kind::ThinFunctionType;
      break;
    }

    llvm::SmallVector<std::pair<NodePointer, bool>, 8> inputs;
    for (unsigned i = 0, e = func->getNumParameters(); i < e; ++i) {
      auto param = func->getParameter(i);
      auto flags = func->getParameterFlags(i);
      auto input = _swift_buildDemanglingForMetadata(param, Dem);

      // If we failed to build the demangling for an input, we have to fail
      // building the demangling for the function type too.
      if (!input)
        return nullptr;

      auto wrapInput = [&](Node::Kind kind) {
        auto parent = Dem.createNode(kind);
        parent->addChild(input, Dem);
        input = parent;
      };
      if (flags.isNoDerivative()) {
        wrapInput(Node::Kind::NoDerivative);
      }
      switch (flags.getOwnership()) {
      case ParameterOwnership::Default:
        /* nothing */
        break;
      case ParameterOwnership::InOut:
        wrapInput(Node::Kind::InOut);
        break;
      case ParameterOwnership::Shared:
        wrapInput(Node::Kind::Shared);
        break;
      case ParameterOwnership::Owned:
        wrapInput(Node::Kind::Owned);
        break;
      }
      if (flags.isIsolated()) {
        wrapInput(Node::Kind::Isolated);
      }
      if (flags.isSending()) {
        wrapInput(Node::Kind::Sending);
      }

      inputs.push_back({input, flags.isVariadic()});
    }

    NodePointer totalInput = nullptr;
    switch (inputs.size()) {
    case 1: {
      auto singleParam = inputs.front();

      // If the sole unlabeled parameter has a non-tuple type, encode
      // the parameter list as a single type.
      if (!singleParam.second) {
        auto singleType = singleParam.first;
        if (singleType->getKind() == Node::Kind::Type)
          singleType = singleType->getFirstChild();
        if (singleType->getKind() != Node::Kind::Tuple) {
          totalInput = singleParam.first;
          break;
        }
      }

      // Otherwise it requires a tuple wrapper.
      SWIFT_FALLTHROUGH;
    }

    // This covers both none and multiple parameters.
    default:
      auto tuple = Dem.createNode(Node::Kind::Tuple);
      for (auto &input : inputs) {
        NodePointer eltType;
        bool isVariadic;
        std::tie(eltType, isVariadic) = input;

        // Tuple element := variadic-marker label? type
        auto tupleElt = Dem.createNode(Node::Kind::TupleElement);

        if (isVariadic)
          tupleElt->addChild(Dem.createNode(Node::Kind::VariadicMarker), Dem);

        if (eltType->getKind() == Node::Kind::Type) {
          tupleElt->addChild(eltType, Dem);
        } else {
          auto type = Dem.createNode(Node::Kind::Type);
          type->addChild(eltType, Dem);
          tupleElt->addChild(type, Dem);
        }

        tuple->addChild(tupleElt, Dem);
      }
      totalInput = tuple;
      break;
    }

    NodePointer parameters = Dem.createNode(Node::Kind::ArgumentTuple);
    NodePointer paramType = Dem.createNode(Node::Kind::Type);

    paramType->addChild(totalInput, Dem);
    parameters->addChild(paramType, Dem);

    NodePointer resultTy = _swift_buildDemanglingForMetadata(func->ResultType,
                                                             Dem);
    if (!resultTy)
      return nullptr;

    NodePointer result = Dem.createNode(Node::Kind::ReturnType);
    result->addChild(resultTy, Dem);

    auto funcNode = Dem.createNode(kind);
    // Add the components of the function-signature production in the same
    // order that the demangler would.
    // TODO: C function type would go here
    if (func->getExtendedFlags().hasSendingResult())
      funcNode->addChild(Dem.createNode(Node::Kind::SendingResultFunctionType),
                         Dem);
    if (func->hasGlobalActor()) {
      auto globalActorTypeNode =
          _swift_buildDemanglingForMetadata(func->getGlobalActor(), Dem);
      if (!globalActorTypeNode)
        return nullptr;
      NodePointer globalActorNode =
          Dem.createNode(Node::Kind::GlobalActorFunctionType);
      globalActorNode->addChild(globalActorTypeNode, Dem);
      funcNode->addChild(globalActorNode, Dem);
    } else if (func->getExtendedFlags().isIsolatedAny()) {
      funcNode->addChild(Dem.createNode(
          Node::Kind::IsolatedAnyFunctionType), Dem);
    } else if (func->getExtendedFlags().isNonisolatedNonsending()) {
      funcNode->addChild(Dem.createNode(
        Node::Kind::NonIsolatedCallerFunctionType), Dem);
    }
    switch (func->getDifferentiabilityKind().Value) {
    case FunctionMetadataDifferentiabilityKind::NonDifferentiable:
      break;
    case FunctionMetadataDifferentiabilityKind::Forward:
      funcNode->addChild(Dem.createNode(
          Node::Kind::DifferentiableFunctionType,
          (Node::IndexType)MangledDifferentiabilityKind::Forward), Dem);
      break;
    case FunctionMetadataDifferentiabilityKind::Reverse:
      funcNode->addChild(Dem.createNode(
          Node::Kind::DifferentiableFunctionType,
          (Node::IndexType)MangledDifferentiabilityKind::Reverse), Dem);
      break;
    case FunctionMetadataDifferentiabilityKind::Normal:
      funcNode->addChild(Dem.createNode(
          Node::Kind::DifferentiableFunctionType,
          (Node::IndexType)MangledDifferentiabilityKind::Normal), Dem);
      break;
    case FunctionMetadataDifferentiabilityKind::Linear:
      funcNode->addChild(Dem.createNode(
          Node::Kind::DifferentiableFunctionType,
          (Node::IndexType)MangledDifferentiabilityKind::Linear), Dem);
      break;
    }
    if (func->isThrowing()) {
      if (auto thrownError = func->getThrownError()) {
        auto thrownErrorTypeNode =
          _swift_buildDemanglingForMetadata(thrownError, Dem);
        if (!thrownErrorTypeNode)
          return nullptr;
        NodePointer thrownErrorNode =
            Dem.createNode(Node::Kind::TypedThrowsAnnotation);
        thrownErrorNode->addChild(thrownErrorTypeNode, Dem);
        funcNode->addChild(thrownErrorNode, Dem);
      } else {
        funcNode->addChild(Dem.createNode(Node::Kind::ThrowsAnnotation), Dem);
      }
    }
    if (func->isSendable()) {
      funcNode->addChild(
          Dem.createNode(Node::Kind::ConcurrentFunctionType), Dem);
    }
    if (func->isAsync())
      funcNode->addChild(Dem.createNode(Node::Kind::AsyncAnnotation), Dem);

    funcNode->addChild(parameters, Dem);
    funcNode->addChild(result, Dem);
    return funcNode;
  }
  case MetadataKind::Metatype: {
    auto metatype = static_cast<const MetatypeMetadata *>(type);
    auto instance = _swift_buildDemanglingForMetadata(metatype->InstanceType,
                                                      Dem);
    if (!instance)
      return nullptr;

    auto typeNode = Dem.createNode(Node::Kind::Type);
    typeNode->addChild(instance, Dem);
    auto node = Dem.createNode(Node::Kind::Metatype);
    node->addChild(typeNode, Dem);
    return node;
  }
  case MetadataKind::Tuple: {
    auto tuple = static_cast<const TupleTypeMetadata *>(type);
    const char *labels = tuple->Labels;
    auto tupleNode = Dem.createNode(Node::Kind::Tuple);
    for (unsigned i = 0, e = tuple->NumElements; i < e; ++i) {
      auto elt = Dem.createNode(Node::Kind::TupleElement);

      // Add a label child if applicable:
      if (labels) {
        // Look for the next space in the labels string.
        if (const char *space = strchr(labels, ' ')) {
          // If there is one, and the label isn't empty, add a label child.
          if (labels != space) {
            auto eltName =
              Dem.createNode(Node::Kind::TupleElementName,
                                  llvm::StringRef(labels, space - labels));
            elt->addChild(eltName, Dem);
          }

          // Skip past the space.
          labels = space + 1;
        }
      }

      // Add the element type child.
      auto eltType =
        _swift_buildDemanglingForMetadata(tuple->getElement(i).Type, Dem);
      if (!eltType)
        return nullptr;

      if (eltType->getKind() == Node::Kind::Type) {
        elt->addChild(eltType, Dem);
      } else {
        auto type = Dem.createNode(Node::Kind::Type);
        type->addChild(eltType, Dem);
        elt->addChild(type, Dem);
      }

      // Add the completed element to the tuple.
      tupleNode->addChild(elt, Dem);
    }
    return tupleNode;
  }
  case MetadataKind::HeapLocalVariable:
  case MetadataKind::HeapGenericLocalVariable:
  case MetadataKind::ErrorObject:
    break;
  case MetadataKind::Opaque:
  default: {
    if (auto builtinType = _buildDemanglerForBuiltinType(type, Dem))
      return builtinType;
    
    // FIXME: Some opaque types do have manglings, but we don't have enough info
    // to figure them out.
    break;
  }
  }
  // Not a type.
  return nullptr;
}

Demangle::NodePointer
swift::_buildDemanglingForGenericType(const TypeContextDescriptor *description,
                                      const void *const *arguments,
                                      Demangle::Demangler &Dem) {
  auto kind = description->getKind();
  if (kind != ContextDescriptorKind::Class &&
      kind != ContextDescriptorKind::Enum &&
      kind != ContextDescriptorKind::Struct)
    return nullptr;

  llvm::SmallVector<NodePointer, 8> demangledGenerics;
  if (!_buildDemanglingForGenericArgs(description,
                                      (const Metadata *const *)arguments,
                                      demangledGenerics, Dem))
    return nullptr;

  return _buildDemanglingForContext(description, demangledGenerics, Dem);
}

#if SWIFT_STDLIB_USE_GENERATED_DEMANGLER
// The writer that is generated from the grammar, in `GeneratedMangledNameStream.swift`, makes the mangled name from
// a list of operations as they are read.  It returns how long the name is, which can be more than the capacity, and -1
// if it can't make the name, which is left to the remangler.
// Reads the mangled name of the type that an extension extends, which `GeneratedExtendedContext.swift` does, and writes a
// description of it: the contexts that it is in, from the outermost, and the generic parameters that are the arguments of
// each.  It returns how many words that is, or -1 for a name that it doesn't know.
SWIFT_CC(swift) SWIFT_RUNTIME_STDLIB_INTERNAL
intptr_t _swift_generatedExtendedContext(const uint8_t *name, size_t length, uintptr_t *words, size_t wordCapacity,
                                         uint8_t *bytes, size_t byteCapacity);

SWIFT_CC(swift) SWIFT_RUNTIME_STDLIB_INTERNAL
intptr_t _swift_generatedStreamMangledName(const uintptr_t *operations, size_t count,
                                           char *output, size_t capacity);

/// Writes the name that the operations say, and returns how long it is, which can be more than the capacity, or -1.
static std::atomic<unsigned long long> generatedStreamed{0}, generatedNotStreamed{0};
/// How many times the writer that works as the operations come left an operation to the other, by the operation
static std::atomic<unsigned long long> generatedDeclined[32];

static intptr_t writeGeneratedName(const uintptr_t *operations, size_t count, char *output,
                                   size_t capacity) {
  auto length = _swift_generatedStreamMangledName(operations, count, output, capacity);
  if (length >= 0) {
    generatedStreamed++;
    return length;
  }
  generatedNotStreamed++;
  if (length <= -2 && -2 - length < 32)
    generatedDeclined[-2 - length]++;
  return -1;
}

SWIFT_CC(swift) SWIFT_RUNTIME_STDLIB_INTERNAL
intptr_t _swift_generatedStreamTierCount(intptr_t tier);

void swift::_swift_generatedStreamTiers(long &second, long &third) {
  second = _swift_generatedStreamTierCount(2);
  third = _swift_generatedStreamTierCount(3);
}

void swift::_swift_generatedStreamCounts(unsigned long long &streamed, unsigned long long &other,
                                         unsigned long long declined[32]) {
  streamed = generatedStreamed.load();
  other = generatedNotStreamed.load();
  for (int i = 0; i < 32; ++i)
    declined[i] = generatedDeclined[i].load();
}

namespace {
// The operations that `GeneratedMangledNameStream.swift` reads, in the same order
enum GeneratedOperation : uintptr_t {
  OpModule, OpNominal, OpProtocol, OpExtension, OpBound, OpNested, OpTuple, OpMetatype,
  OpExistentialMetatype, OpComposition, OpTypeAlias, OpFunction, OpPack, OpInteger,
  OpNegativeInteger, OpBuiltin, OpBuiltinVector, OpGenericParameter, OpRequirementName,
  OpConstrainedExistential,
  // Where the text of a generic type has `y`, after its base and before its arguments, and where a tuple has `_`,
  // after its first element: the text that comes before is complete, as the writer that works as the operations
  // come needs
  OpBoundBegin, OpTupleSeparator,
  // The parts of a function type, in the order that its text has them: the result as `y` if it is `()`; the modifiers
  // that follow a parameter's type; the end of the parameters, which is `y` for none and `t` if they are written as a tuple;
  // and the two places in the attributes where the type that is thrown and the global actor come between them
  OpEmptyResult, OpParameterModifiers, OpParamsEnd, OpFunctionAttributes1, OpFunctionAttributes2,
  // The parts of a requirement of a constrained existential, in the order of its text: the name of the associated type that
  // is constrained, after the other type, and what ends the requirement, after the protocol of the name if it has one
  OpRequirementEnd,
  // The label of the element of a tuple that was just written, if it has one: a name
  OpTupleLabel,
  // Where the elements of a tuple begin, and the end of each element, which is after its label
  OpTupleBegin, OpTupleElement
};

// What a builtin type is, for `OpBuiltin`, in the same order as in the Swift file
enum GeneratedBuiltin : uintptr_t {
  BuiltinInteger, BuiltinFloat, BuiltinRawPointer, BuiltinNativeObject, BuiltinBridgeObject,
  BuiltinUnsafeValueBuffer, BuiltinDefaultActorStorage, BuiltinNonDefaultDistributedActorStorage,
  BuiltinExecutor, BuiltinWord, BuiltinUnknownObject, BuiltinIntLiteral
};

struct GeneratedReplay {
  llvm::SmallVector<uintptr_t, 64> ops;
  bool ok = true;
  unsigned depth = 0;
  /// What the first thing that can't be replayed is, for the log
  const char *why = nullptr;
  /// Whether the types that are made are made without the arguments of the generic types in them,
  /// because the arguments are made after the type, in the groups that the levels of it say
  bool unbound = false;

  /// Adds a name as the address and the length of `text`, which has to outlive the replay.
  void name(StringRef text) {
    ops.push_back(reinterpret_cast<uintptr_t>(text.data()));
    ops.push_back(text.size());
  }

  /// The name of a declaration, which is a plain one, or one of a related entity, which has the
  /// name and then the kind of what it is related by
  void declaration(NodePointer node, bool asType = false) {
    uintptr_t style = asType ? 2 : 0;
    if (node->getKind() == Node::Kind::Identifier) {
      ops.push_back(style);
      return name(node->getText());
    }
    if (node->getKind() == Node::Kind::RelatedEntityDeclName && node->getNumChildren() == 2 &&
        node->getChild(0)->getKind() == Node::Kind::Identifier &&
        node->getChild(1)->getKind() == Node::Kind::Identifier) {
      ops.push_back(style | 1);
      name(node->getChild(1)->getText());
      return name(node->getChild(0)->getText());
    }
    ok = false;
  }

  /// A protocol, in a `Type` or not, as a type if `asType`
  void protocol(NodePointer node, bool asType) {
    while (node->getKind() == Node::Kind::Type && node->getNumChildren() == 1)
      node = node->getFirstChild();
    if (node->getKind() != Node::Kind::Protocol || node->getNumChildren() != 2)
      return void(ok = false);
    replay(node->getChild(0));
    ops.push_back(OpProtocol);
    declaration(node->getChild(1), asType);
  }

  /// A builtin type, by the name that the runtime gives it
  void builtin(StringRef text) {
    if (!text.consume_front("Builtin."))
      return void(ok = false);
    builtinName(text);
  }

  /// A builtin type by the part of its name that is after `Builtin.`
  void builtinName(StringRef text) {
    if (text.consume_front("Vec")) {
      // `Vec4xInt8`: how many, `x`, and the type of each
      unsigned count = 0;
      size_t x = text.find('x');
      if (x == StringRef::npos || text.substr(0, x).getAsInteger(10, count))
        return void(ok = false);
      builtinName(text.substr(x + 1));
      ops.push_back(OpBuiltinVector);
      ops.push_back(count);
      return;
    }
    uintptr_t kind, number = 0;
    unsigned bits;
    if (text == "IntLiteral") {
      kind = BuiltinIntLiteral;
    } else if (text.consume_front("Int") && !text.getAsInteger(10, bits)) {
      kind = BuiltinInteger, number = bits;
    } else if (text.consume_front("FPIEEE") && !text.getAsInteger(10, bits)) {
      kind = BuiltinFloat, number = bits;
    } else if (text == "RawPointer") {
      kind = BuiltinRawPointer;
    } else if (text == "NativeObject") {
      kind = BuiltinNativeObject;
    } else if (text == "BridgeObject") {
      kind = BuiltinBridgeObject;
    } else if (text == "UnsafeValueBuffer") {
      kind = BuiltinUnsafeValueBuffer;
    } else if (text == "DefaultActorStorage") {
      kind = BuiltinDefaultActorStorage;
    } else if (text == "NonDefaultDistributedActorStorage") {
      kind = BuiltinNonDefaultDistributedActorStorage;
    } else if (text == "Executor") {
      kind = BuiltinExecutor;
    } else if (text == "Word") {
      kind = BuiltinWord;
    } else if (text == "UnknownObject") {
      kind = BuiltinUnknownObject;
    } else {
      return void(ok = false);
    }
    ops.push_back(OpBuiltin);
    ops.push_back(kind);
    ops.push_back(number);
  }

  /// The flags of a parameter of a function from what its type is wrapped in, and the type that is inside.
  NodePointer peelParameter(NodePointer node, bool variadic, uintptr_t &bits) {
    // bit 0 no derivative, 1-2 convention (inout, shared, owned), 3 isolated, 4 sending, 5 variadic
    bits = variadic ? 1 << 5 : 0;
    for (;;) {
      auto kind = node->getKind();
      if (kind == Node::Kind::Type && node->getNumChildren() == 1) {
        node = node->getFirstChild();
        continue;
      }
      if (kind == Node::Kind::Sending)
        bits |= 1 << 4;
      else if (kind == Node::Kind::Isolated)
        bits |= 1 << 3;
      else if (kind == Node::Kind::InOut)
        bits |= 1 << 1;
      else if (kind == Node::Kind::Shared)
        bits |= 2 << 1;
      else if (kind == Node::Kind::Owned)
        bits |= 3 << 1;
      else if (kind == Node::Kind::NoDerivative)
        bits |= 1;
      else
        break;
      if (node->getNumChildren() != 1) {
        ok = false;
        break;
      }
      node = node->getFirstChild();
    }
    return node;
  }

  /// The operations for a function type, in the order that its text has its parts: the result, the parameters (each with
  /// what follows its type, and `_` after the first if they are written as a tuple), the attributes, with the type that is
  /// thrown and the global actor between them, and the end.  What makes the operations of a type is given.
  template <typename Result, typename Parameter, typename Thrown, typename Actor>
  void functionOps(uintptr_t flags, llvm::ArrayRef<uintptr_t> parameterFlags, bool wrapped,
                   Result emitResult, Parameter emitParameter, Thrown emitThrown, Actor emitActor) {
    emitResult();
    unsigned count = parameterFlags.size();
    for (unsigned i = 0; i < count && ok; ++i) {
      emitParameter(i);
      if (parameterFlags[i]) {
        ops.push_back(OpParameterModifiers);
        ops.push_back(parameterFlags[i]);
      }
      if (i == 0 && wrapped)
        ops.push_back(OpTupleSeparator);
    }
    ops.push_back(OpParamsEnd);
    ops.push_back(wrapped);
    ops.push_back(count);
    ops.push_back(OpFunctionAttributes1);
    ops.push_back(flags);
    if (((flags >> 6) & 3) == 2)
      emitThrown();
    ops.push_back(OpFunctionAttributes2);
    ops.push_back(flags);
    if (((flags >> 11) & 3) == 3)
      emitActor();
    if (!ok)
      return;
    ops.push_back(OpFunction);
    ops.push_back(flags);
    ops.push_back(count);
    for (auto bits : parameterFlags)
      ops.push_back(bits);
  }

  /// Whether the parameters of a function are written as a tuple: there are several, or the one is variadic or is a
  /// tuple that has nothing written after it
  static bool parametersAreATuple(llvm::ArrayRef<uintptr_t> parameterFlags, bool firstIsATuple) {
    if (parameterFlags.size() >= 2)
      return true;
    if (parameterFlags.size() == 1)
      return (parameterFlags[0] & (1 << 5)) || (!(parameterFlags[0] & 31) && firstIsATuple);
    return false;
  }

  /// A function type: the types of the parameters, the result, the type that it throws if it is
  /// typed, and the global actor if it has one, and then the flags and the parameters' flags
  void function(NodePointer node) {
    uintptr_t flags;
    switch (node->getKind()) {
    case Node::Kind::FunctionType: flags = 0; break;
    case Node::Kind::NoEscapeFunctionType: flags = 1; break;
    case Node::Kind::ObjCBlock: flags = 2; break;
    case Node::Kind::CFunctionPointer: flags = 3; break;
    case Node::Kind::ThinFunctionType: flags = 4; break;
    case Node::Kind::CalledOnceFunctionType: flags = 5; break;
    case Node::Kind::CalledAtMostOnceFunctionType: flags = 6; break;
    default: return void(ok = false);
    }
    // bits 0-2 the kind, 3 async, 4 sendable, 5 sending result, 6-7 throws (untyped, typed),
    // 8-10 differentiable (forward, reverse, normal, linear), 11-12 isolation (any, nonsending, actor)
    NodePointer arguments = nullptr, result = nullptr, thrown = nullptr, actor = nullptr;
    for (auto child : *node) {
      switch (child->getKind()) {
      case Node::Kind::SendingResultFunctionType: flags |= 1 << 5; break;
      case Node::Kind::GlobalActorFunctionType:
        if (child->getNumChildren() != 1)
          return void(ok = false);
        flags |= 3 << 11, actor = child->getFirstChild();
        break;
      case Node::Kind::IsolatedAnyFunctionType: flags |= 1 << 11; break;
      case Node::Kind::NonIsolatedCallerFunctionType: flags |= 2 << 11; break;
      case Node::Kind::DifferentiableFunctionType:
        switch ((char)child->getIndex()) {
        case 'f': flags |= 1 << 8; break;
        case 'r': flags |= 2 << 8; break;
        case 'd': flags |= 3 << 8; break;
        case 'l': flags |= 4 << 8; break;
        default: return void(ok = false);
        }
        break;
      case Node::Kind::ThrowsAnnotation: flags |= 1 << 6; break;
      case Node::Kind::TypedThrowsAnnotation:
        if (child->getNumChildren() != 1)
          return void(ok = false);
        flags |= 2 << 6, thrown = child->getFirstChild();
        break;
      case Node::Kind::ConcurrentFunctionType: flags |= 1 << 4; break;
      case Node::Kind::AsyncAnnotation: flags |= 1 << 3; break;
      case Node::Kind::ArgumentTuple: arguments = child; break;
      case Node::Kind::ReturnType: result = child; break;
      default: return void(ok = false);
      }
    }
    if (!arguments || !result || arguments->getNumChildren() != 1 || result->getNumChildren() != 1)
      return void(ok = false);

    // The parameters are the elements of a tuple, or a single parameter that isn't a tuple
    llvm::SmallVector<NodePointer, 8> parameterTypes;
    llvm::SmallVector<uintptr_t, 8> parameterFlags;
    NodePointer inner = arguments->getFirstChild();
    while (inner->getKind() == Node::Kind::Type && inner->getNumChildren() == 1)
      inner = inner->getFirstChild();
    if (inner->getKind() == Node::Kind::Tuple) {
      for (auto element : *inner) {
        if (element->getKind() != Node::Kind::TupleElement || element->getNumChildren() == 0)
          return void(ok = false);
        bool variadic = element->getFirstChild()->getKind() == Node::Kind::VariadicMarker;
        if (element->getNumChildren() != (variadic ? 2 : 1))
          return void(ok = false);
        uintptr_t bits;
        parameterTypes.push_back(peelParameter(element->getLastChild(), variadic, bits));
        parameterFlags.push_back(bits);
      }
    } else {
      uintptr_t bits;
      parameterTypes.push_back(peelParameter(inner, false, bits));
      parameterFlags.push_back(bits);
    }
    if (!ok)
      return;
    auto resultType = unwrapType(result->getFirstChild());
    bool wrapped = parametersAreATuple(
        parameterFlags, !parameterTypes.empty() && parameterTypes[0]->getKind() == Node::Kind::Tuple);
    functionOps(
        flags, parameterFlags, wrapped,
        [&] {
          if (resultType->getKind() == Node::Kind::Tuple && resultType->getNumChildren() == 0)
            ops.push_back(OpEmptyResult);
          else
            replay(result->getFirstChild());
        },
        [&](unsigned i) { replay(parameterTypes[i]); }, [&] { replay(thrown); }, [&] { replay(actor); });
  }

  static NodePointer unwrapType(NodePointer node) {
    while (node->getKind() == Node::Kind::Type && node->getNumChildren() == 1)
      node = node->getFirstChild();
    return node;
  }

  static bool isBoundGeneric(Node::Kind kind) {
    return kind == Node::Kind::BoundGenericStructure || kind == Node::Kind::BoundGenericClass ||
           kind == Node::Kind::BoundGenericEnum || kind == Node::Kind::BoundGenericOtherNominalType;
  }

  static bool isNominal(Node::Kind kind) {
    return kind == Node::Kind::Structure || kind == Node::Kind::Class || kind == Node::Kind::Enum ||
           kind == Node::Kind::OtherNominalType || kind == Node::Kind::TypeAlias ||
           kind == Node::Kind::Protocol;
  }

  /// Whether a type has generic arguments, or is in a type or an extension that has
  static bool specialized(NodePointer node) {
    for (node = unwrapType(node);;) {
      auto kind = node->getKind();
      if (isBoundGeneric(kind))
        return true;
      if (isNominal(kind) && node->getNumChildren() > 0)
        node = unwrapType(node->getFirstChild());
      else if (kind == Node::Kind::Extension && node->getNumChildren() > 1)
        node = unwrapType(node->getChild(1));
      else
        return false;
    }
  }

  /// A type that has generic arguments, or is in one that has: the type without any, and then
  /// the arguments in a group for each of the types that it is in, from the outermost, and the
  /// one that it is, as the remangler does, with no arguments for a type that isn't generic
  void specializedType(NodePointer type) {
    llvm::SmallVector<NodePointer, 4> groups;
    for (auto node = unwrapType(type);;) {
      auto kind = node->getKind();
      if (isBoundGeneric(kind) && node->getNumChildren() == 2) {
        groups.push_back(node->getChild(1));
        auto nominal = unwrapType(node->getFirstChild());
        if (nominal->getNumChildren() == 0)
          return void(ok = false);
        node = unwrapType(nominal->getFirstChild());
      } else if (isNominal(kind) && node->getNumChildren() > 0) {
        groups.push_back(nullptr);
        node = unwrapType(node->getFirstChild());
      } else if (kind == Node::Kind::Extension && node->getNumChildren() > 1) {
        node = unwrapType(node->getChild(1));
      } else {
        break;
      }
    }
    std::reverse(groups.begin(), groups.end());
    // The type, with the types that it is in, without the arguments of any
    unbound = true;
    replayNode(unwrapType(type));
    unbound = false;
    if (!ok)
      return;
    // `y`, and the arguments of each level with `_` between the levels
    ops.push_back(OpBoundBegin);
    bool firstGroup = true;
    for (auto group : groups) {
      if (!firstGroup)
        ops.push_back(OpTupleSeparator);
      firstGroup = false;
      if (group)
        typeList(group);
    }
    if (!ok)
      return;
    if (groups.size() == 1) {
      ops.push_back(OpBound);
      ops.push_back(groups[0]->getNumChildren());
      return;
    }
    ops.push_back(OpNested);
    ops.push_back(groups.size());
    for (auto group : groups)
      ops.push_back(group ? group->getNumChildren() : 0);
  }

  void typeList(NodePointer list) {
    if (list->getKind() != Node::Kind::TypeList)
      ok = false;
    else
      for (auto child : *list)
        replay(child);
  }

  /// Replays a node, unless a failure has happened, and fails if the nesting is deeper than 64.
  /// Records the kind of the first node that fails in `why`.
  /// A requirement that a type is the same as an associated type of the type that is constrained: the other
  /// type, the name and the protocol of the associated type, and the parameter that has it.  Only a member of
  /// `Self` or of a generic parameter is written this way.
  void requirementOf(NodePointer subject, NodePointer other) {
    while (subject->getKind() == Node::Kind::Type && subject->getNumChildren() == 1)
      subject = subject->getFirstChild();
    if (subject->getKind() != Node::Kind::DependentMemberType || subject->getNumChildren() != 2)
      return void(ok = false);
    auto base = subject->getFirstChild();
    while (base->getKind() == Node::Kind::Type && base->getNumChildren() == 1)
      base = base->getFirstChild();
    uintptr_t depth, index;
    if (base->getKind() == Node::Kind::ConstrainedExistentialSelf) {
      depth = index = (uintptr_t)-1;
    } else if (base->getKind() == Node::Kind::DependentGenericParamType && base->getNumChildren() == 2) {
      depth = base->getChild(0)->getIndex();
      index = base->getChild(1)->getIndex();
    } else {
      return void(ok = false);
    }
    auto reference = subject->getChild(1);
    if (reference->getKind() != Node::Kind::DependentAssociatedTypeRef ||
        reference->getNumChildren() == 0 || reference->getNumChildren() > 2 ||
        reference->getFirstChild()->getKind() != Node::Kind::Identifier)
      return void(ok = false);
    replay(other);
    ops.push_back(OpRequirementName);
    name(reference->getFirstChild()->getText());
    bool inProtocol = reference->getNumChildren() == 2;
    if (inProtocol)
      protocol(reference->getChild(1), true);
    ops.push_back(OpRequirementEnd);
    ops.push_back(inProtocol);
    ops.push_back(depth);
    ops.push_back(index);
  }

  void replay(NodePointer node) {
    if (!ok)
      return;
    if (++depth > 64) {
      ok = false;
      return;
    }
    replayNode(node);
    if (!ok && !why)
      why = Demangle::getNodeKindString(node->getKind());
    --depth;
  }

  /// Adds the operations for a node by its kind, and fails for a kind or a shape that the writer
  /// has no operation for.
  void replayNode(NodePointer node) {
    switch (node->getKind()) {
    case Node::Kind::Type:
      if (node->getNumChildren() != 1)
        return void(ok = false);
      return replay(node->getFirstChild());
    case Node::Kind::Module:
      if (!node->hasText())
        return void(ok = false);
      ops.push_back(OpModule);
      return name(node->getText());
    case Node::Kind::Structure:
    case Node::Kind::Class:
    case Node::Kind::Enum:
    case Node::Kind::OtherNominalType: {
      if (node->getNumChildren() != 2)
        return void(ok = false);
      if (!unbound && specialized(node))
        return specializedType(node);
      replay(node->getChild(0));
      uintptr_t kind = node->getKind() == Node::Kind::Class      ? 0
                       : node->getKind() == Node::Kind::Enum     ? 1
                       : node->getKind() == Node::Kind::Structure ? 2
                                                                  : 3;
      ops.push_back(OpNominal);
      ops.push_back(kind);
      return declaration(node->getChild(1));
    }
    case Node::Kind::TypeAlias:
      if (node->getNumChildren() != 2)
        return void(ok = false);
      if (!unbound && specialized(node))
        return specializedType(node);
      replay(node->getChild(0));
      ops.push_back(OpTypeAlias);
      return declaration(node->getChild(1));
    case Node::Kind::Protocol:
      return protocol(node, false);
    case Node::Kind::Extension:
      if (node->getNumChildren() != 2)
        return void(ok = false);
      replay(node->getChild(1));
      replay(node->getChild(0));
      ops.push_back(OpExtension);
      return;
    case Node::Kind::BoundGenericStructure:
    case Node::Kind::BoundGenericClass:
    case Node::Kind::BoundGenericEnum:
    case Node::Kind::BoundGenericOtherNominalType:
      if (node->getNumChildren() != 2)
        return void(ok = false);
      // Without the arguments, if they are made after, with those of the types that it is in
      if (unbound)
        return replay(node->getChild(0));
      return specializedType(node);
    case Node::Kind::Tuple: {
      bool first = true;
      ops.push_back(OpTupleBegin);
      for (auto element : *node) {
        if (element->getKind() != Node::Kind::TupleElement || element->getNumChildren() == 0)
          return void(ok = false);
        replay(element->getLastChild());
        auto label = element->getFirstChild();
        if (label->getKind() == Node::Kind::TupleElementName && element->getNumChildren() == 2) {
          ops.push_back(OpTupleLabel);
          name(label->getText());
        }
        ops.push_back(OpTupleElement);
        if (first)
          ops.push_back(OpTupleSeparator);
        first = false;
      }
      ops.push_back(OpTuple);
      ops.push_back(node->getNumChildren());
      for (auto element : *node) {
        auto label = element->getFirstChild();
        if (label->getKind() == Node::Kind::TupleElementName && element->getNumChildren() == 2) {
          name(label->getText());
        } else if (element->getNumChildren() == 1) {
          ops.push_back(0);
          ops.push_back(0);
        } else {
          return void(ok = false);
        }
        ops.push_back(0);
      }
      return;
    }
    case Node::Kind::Metatype:
      if (node->getNumChildren() != 1)
        return void(ok = false);
      replay(node->getFirstChild());
      return void(ops.push_back(OpMetatype));
    case Node::Kind::ExistentialMetatype:
      if (node->getNumChildren() != 1)
        return void(ok = false);
      replay(node->getFirstChild());
      return void(ops.push_back(OpExistentialMetatype));
    case Node::Kind::ProtocolList:
    case Node::Kind::ProtocolListWithAnyObject:
    case Node::Kind::ProtocolListWithClass: {
      auto kind = node->getKind();
      if (node->getNumChildren() != (kind == Node::Kind::ProtocolListWithClass ? 2 : 1))
        return void(ok = false);
      auto list = node->getFirstChild();
      // The protocols of the other two are in a list, which is in a list of protocols
      if (kind != Node::Kind::ProtocolList) {
        if (list->getKind() != Node::Kind::ProtocolList || list->getNumChildren() != 1)
          return void(ok = false);
        list = list->getFirstChild();
      } else if (list->getKind() != Node::Kind::TypeList) {
        return void(ok = false);
      }
      // The `_` after the first protocol is made as the first is
      bool first = true;
      for (auto child : *list) {
        replay(child);
        if (first)
          ops.push_back(OpTupleSeparator);
        first = false;
      }
      if (kind == Node::Kind::ProtocolListWithClass)
        replay(node->getChild(1));
      ops.push_back(OpComposition);
      ops.push_back(list->getNumChildren());
      ops.push_back(kind == Node::Kind::ProtocolList                 ? 0
                    : kind == Node::Kind::ProtocolListWithAnyObject ? 1
                                                                     : 2);
      return;
    }
    case Node::Kind::FunctionType:
    case Node::Kind::NoEscapeFunctionType:
    case Node::Kind::ObjCBlock:
    case Node::Kind::CFunctionPointer:
    case Node::Kind::ThinFunctionType:
    case Node::Kind::CalledOnceFunctionType:
    case Node::Kind::CalledAtMostOnceFunctionType:
      return function(node);
    case Node::Kind::Pack: {
      bool first = true;
      for (auto child : *node) {
        replay(child);
        if (first)
          ops.push_back(OpTupleSeparator);
        first = false;
      }
      ops.push_back(OpPack);
      ops.push_back(node->getNumChildren());
      return;
    }
    case Node::Kind::Integer:
      ops.push_back(OpInteger);
      ops.push_back(node->getIndex());
      return;
    case Node::Kind::NegativeInteger:
      // The index is the number, and so the magnitude is what it is when it is negated, without overflowing for the least
      ops.push_back(OpNegativeInteger);
      ops.push_back(0 - (uintptr_t)node->getIndex());
      return;
    case Node::Kind::BuiltinTypeName:
      if (!node->hasText())
        return void(ok = false);
      return builtin(node->getText());
    case Node::Kind::DependentGenericParamType:
      if (node->getNumChildren() != 2)
        return void(ok = false);
      ops.push_back(OpGenericParameter);
      ops.push_back(node->getChild(0)->getIndex());
      ops.push_back(node->getChild(1)->getIndex());
      return;
    case Node::Kind::ConstrainedExistentialSelf:
      // Which the writer spells `s`, and not as the parameter 0 0
      ops.push_back(OpGenericParameter);
      ops.push_back((uintptr_t)-1);
      ops.push_back((uintptr_t)-1);
      return;
    case Node::Kind::ConstrainedExistential: {
      if (node->getNumChildren() != 2 ||
          node->getChild(1)->getKind() != Node::Kind::ConstrainedExistentialRequirementList ||
          node->getChild(1)->getNumChildren() == 0)
        return void(ok = false);
      replay(node->getFirstChild());
      auto requirements = node->getChild(1);
      bool first = true;
      for (auto requirement : *requirements) {
        if (requirement->getKind() != Node::Kind::DependentGenericSameTypeRequirement ||
            requirement->getNumChildren() != 2)
          return void(ok = false);
        requirementOf(requirement->getChild(0), requirement->getChild(1));
        // The `_` comes after the first requirement
        if (first)
          ops.push_back(OpTupleSeparator);
        first = false;
      }
      ops.push_back(OpConstrainedExistential);
      ops.push_back(requirements->getNumChildren());
      return;
    }
    default:
      return void(ok = false);
    }
  }
};
} // namespace

/// Writes the mangled name of the type in `node` into `name`, and returns true. Returns false if
/// the tree has a node that can't be replayed or the writer fails, and then `why`, if given, says
/// what failed.
bool swift::_swift_generatedMangledName(NodePointer node, std::string &name,
                                        const char **why) {
  GeneratedReplay replay;
  replay.replay(node);
  if (why)
    *why = replay.why;
  if (!replay.ok || replay.ops.empty())
    return false;
  char buffer[256];
  auto length = writeGeneratedName(replay.ops.data(), replay.ops.size(), buffer, sizeof(buffer));
  if (length < 0) {
    if (why)
      *why = "the writer";
    return false;
  }
  if ((size_t)length <= sizeof(buffer)) {
    name.assign(buffer, length);
    return true;
  }
  name.resize(length);
  return writeGeneratedName(replay.ops.data(), replay.ops.size(), &name[0], length) == length;
}
#endif

#if SWIFT_STDLIB_USE_GENERATED_DEMANGLER
namespace {
/// Makes the operations for the mangled name of a type from its metadata, as `GeneratedReplay` does from the
/// demangling that `_swift_buildDemanglingForMetadata` makes of it, without making that.  It does what that
/// does for the types that it knows, and says that it can't (`ok` is false) for the rest, which are left to
/// that and to the remangler: an extension context, an anonymous context, an extended existential, a type
/// that an Objective-C protocol is in, and a generic type that has an argument that isn't a key argument.
struct GeneratedWalker : GeneratedReplay {
  /// The metadata of the generic argument `index` of a type, which is a type, a pack or a value
  using Arguments = llvm::ArrayRef<MetadataPackOrValue>;

  /// Records that the type can't be made, and why
  void decline(const char *reason) {
    if (ok)
      why = reason;
    ok = false;
  }

  /// The bytes of the names that the types that extensions extend have, which the operations refer to
  std::deque<std::array<char, 512>> extensionNames;

  /// The arguments of one of the types that the name is of, which are made after the type, and how many arguments of the
  /// metadata they stand for: either that many of the arguments of the metadata, or the generic parameters that an
  /// extension has for them
  struct Group {
    unsigned count = 0;
    /// How many arguments of the metadata that the group has none of, because they are the extension's
    unsigned skip = 0;
    bool fixed = false;
    llvm::SmallVector<uintptr_t, 8> operations;
  };

  /// A type that is made by operations for a name that is C text that is stable, and its length
  void cname(const char *text) { name(StringRef(text)); }

  /// The operations for a type's metadata
  void walk(const Metadata *type) {
    if (!ok)
      return;
    if (++depth > 64)
      return decline("a type nested too deeply");
    walkType(type);
    --depth;
  }

  /// The operations for the context of a type or protocol, and for the type itself, which has its generic arguments
  /// if it has any.  `arguments` is the arguments of the type, which are for each of the types in the context that has any,
  /// from the outermost.
  void walkContext(const ContextDescriptor *context, Arguments arguments) {
    // The contexts, from the type to the module
    llvm::SmallVector<const ContextDescriptor *, 8> path;
    for (auto parent = context; parent; parent = parent->Parent)
      path.push_back(parent);

    // The number of arguments that each type has that isn't one of what it is in: from the outermost, and 0 for a
    // type that isn't generic or adds none
    llvm::SmallVector<Group, 4> groups;
    unsigned used = 0;
    bool specialized = false;
    // Where the operations of this context begin, which the type that an extension extends comes before
    size_t start = ops.size();
    for (auto component : llvm::reverse(path)) {
      switch (auto kind = component->getKind()) {
      case ContextDescriptorKind::Module:
        ops.push_back(OpModule);
        cname(llvm::cast<ModuleContextDescriptor>(component)->Name.get());
        break;
      case ContextDescriptorKind::Extension: {
        auto extension = llvm::cast<ExtensionContextDescriptor>(component);
        // The type that is extended, from the name that the extension has of it: the contexts that it is in, from the
        // outermost, and the generic parameters that are the arguments of each
        auto extended = extension->getMangledExtendedContext();
        auto &store = extensionNames.emplace_back();
        uintptr_t words[128];
        intptr_t wordCount = _swift_generatedExtendedContext(reinterpret_cast<const uint8_t *>(extended.data()),
                                                             extended.size(), words, 128,
                                                             reinterpret_cast<uint8_t *>(store.data()), store.size());
        if (wordCount < 1)
          return decline("an extension of a type that isn't known");
        // The type, without arguments, is made after the operations of what the extension is in, so it is moved before them
        size_t before = ops.size();
        llvm::SmallVector<Group, 4> extendedGroups;
        size_t at = 1;
        for (uintptr_t level = 0; level < words[0]; ++level) {
          uintptr_t levelKind = words[at], nominalKind = words[at + 1], value = words[at + 2], length = words[at + 3],
                    argumentCount = words[at + 4];
          uintptr_t groupCount = words[at + 5];
          uintptr_t groupCounts[4] = {words[at + 6], words[at + 7], words[at + 8] & 0xff, words[at + 8] >> 8};
          const uintptr_t *argumentWords = &words[at + 9];
          at += 9 + 2 * argumentCount;
          if (levelKind == 0) {
            ops.push_back(OpModule);
            name(StringRef(store.data() + value, length));
            continue;
          }
          size_t firstGroup = extendedGroups.size();
          if (levelKind == 1) {
            auto base = reinterpret_cast<const ContextDescriptor *>(value);
            if (!llvm::isa<TypeContextDescriptor>(base))
              return decline("an extension of something that isn't a type");
            for (auto context = base; context; context = context->Parent) {
              if (context->getKind() == ContextDescriptorKind::Module)
                continue;
              if (!llvm::isa<TypeContextDescriptor>(context))
                return decline("an extension of a type that is in an extension");
              extendedGroups.push_back(Group());
            }
            walkContext(base, {});
            if (!ok)
              return;
          } else {
            ops.push_back(OpNominal);
            ops.push_back(nominalKind);
            ops.push_back(0);
            name(StringRef(store.data() + value, length));
            extendedGroups.push_back(Group());
          }
          // The arguments are of the innermost type of the level, or of each of the types if it says how many each has
          if (argumentCount) {
            size_t levelsOfType = extendedGroups.size() - firstGroup;
            size_t groupsWithArguments = groupCount ? groupCount : 1;
            if (groupCount && groupCount != levelsOfType)
              return decline("an extension of a type that has arguments that aren't of its levels");
            size_t taken = 0;
            for (size_t g = 0; g < groupsWithArguments; ++g) {
              auto &group = extendedGroups[groupCount ? firstGroup + g : extendedGroups.size() - 1];
              unsigned n = groupCount ? groupCounts[g] : argumentCount;
              group.count = n;
              group.fixed = n != 0;
              for (unsigned i = 0; i < n; ++i, ++taken) {
                group.operations.push_back(OpGenericParameter);
                group.operations.push_back(argumentWords[2 * taken]);
                group.operations.push_back(argumentWords[2 * taken + 1]);
              }
            }
          }
          (void)firstGroup;
        }
        if (extendedGroups.empty())
          return decline("an extension of a type that isn't a nominal one");
        // How many of the arguments of the metadata are of the extension: they are the first
        unsigned count = 0;
        if (!arguments.empty()) {
          if (auto generics = component->getGenericContext()) {
            if (generics->getGenericPackShapeHeader().NumPacks)
              return decline("an extension that has a pack");
            unsigned parameters = generics->getGenericContextHeader().NumParams;
            if (parameters > used) {
              count = parameters - used;
              used = parameters;
            }
          }
        }
        if (extendedGroups.back().fixed) {
          // A type that has arguments, in a module, has those of the metadata that the extension has, as the remangler writes
          // it; in another type it has those that the name has, and the arguments of the metadata that are the extension's
          // aren't written
          if (extendedGroups.size() != 1)
            return decline("an extension of a type that has arguments, in another type");
          extendedGroups.back().fixed = false;
          extendedGroups.back().operations.clear();
          extendedGroups.back().count = count;
        } else if (count) {
          extendedGroups.front().skip = count;
        }
        std::rotate(ops.begin() + start, ops.begin() + before, ops.end());
        ops.push_back(OpExtension);
        for (auto &group : extendedGroups) {
          if (group.count)
            specialized = true;
          groups.push_back(std::move(group));
        }
        break;
      }
      case ContextDescriptorKind::Protocol: {
        auto protocol = llvm::cast<ProtocolDescriptor>(component);
        ops.push_back(OpProtocol);
        ops.push_back(0);
        cname(protocol->Name.get());
        break;
      }
      default: {
        auto type = llvm::dyn_cast<TypeContextDescriptor>(component);
        if (!type)
          return decline("an anonymous context");
        auto identity = ParsedTypeIdentity::parse(type);
        uintptr_t nominal;
        bool alias = false;
        switch (kind) {
        case ContextDescriptorKind::Class: nominal = 0; break;
        case ContextDescriptorKind::Enum: nominal = 1; break;
        case ContextDescriptorKind::Struct: nominal = 2; break;
        default: nominal = 3; break;
        }
        // A type that Clang imported has a stable mangling of its own
        if (identity.isCTypedef())
          alias = true;
        else if (nominal != 2 && _isCImportedTagType(type, identity))
          nominal = 2;
        if (alias) {
          ops.push_back(OpTypeAlias);
        } else {
          ops.push_back(OpNominal);
          ops.push_back(nominal);
        }
        if (identity.isAnyRelatedEntity()) {
          ops.push_back(1);
          name(identity.getABIName());
          name(identity.getRelatedEntityName());
        } else {
          ops.push_back(0);
          name(identity.getABIName());
        }
        unsigned count = 0;
        if (!arguments.empty()) {
          if (auto generics = component->getGenericContext()) {
            unsigned parameters = generics->getGenericContextHeader().NumParams;
            if (parameters > used) {
              count = parameters - used;
              used = parameters;
            }
          }
        }
        groups.push_back(Group{count, 0, false, {}});
        if (count)
          specialized = true;
        break;
      }
      }
      if (!ok)
        return;
    }
    if (!specialized || groups.empty())
      return;
    // The arguments, which are made after the type, for each of its levels, with `_` between the levels
    ops.push_back(OpBoundBegin);
    size_t next = 0;
    for (size_t level = 0; level < groups.size(); ++level) {
      if (level > 0)
        ops.push_back(OpTupleSeparator);
      // The arguments of the metadata that the extension has, which the name doesn't have
      next += groups[level].skip;
      argumentIndex += groups[level].skip;
      if (groups[level].fixed) {
        for (auto word : groups[level].operations)
          ops.push_back(word);
        continue;
      }
      for (unsigned i = 0; i < groups[level].count && ok; ++i)
        walkArgument(arguments[next++], context);
    }
    if (!ok)
      return;
    if (groups.size() == 1) {
      ops.push_back(OpBound);
      ops.push_back(groups[0].count);
      return;
    }
    ops.push_back(OpNested);
    ops.push_back(groups.size());
    for (auto &group : groups)
      ops.push_back(group.count);
  }

  /// The operations for one generic argument, whose kind the generic parameter says
  void walkArgument(MetadataPackOrValue argument, const ContextDescriptor *context) {
    // The kind of an argument is that of the parameter that it is for: they are in the same order
    auto &index = argumentIndex;
    auto generics = static_cast<const TypeContextDescriptor *>(context)->getGenericContext();
    auto parameters = generics->getGenericParams();
    auto packHeader = generics->getGenericPackShapeHeader();
    auto packDescriptors = generics->getGenericPackShapeDescriptors();
    auto param = parameters[index];
    switch (param.getKind()) {
    case GenericParamKind::Type:
      walk(argument.getMetadata());
      break;
    case GenericParamKind::TypePack: {
      auto packDescriptor = packDescriptors[packIndex];
      MetadataPackPointer pack(argument.getMetadataPack());
      size_t count = reinterpret_cast<size_t>(shapeCounts[packDescriptor.ShapeClass]);
      (void)packHeader;
      for (size_t i = 0; i < count; ++i) {
        walk(pack.getElements()[i]);
        // The `_` after the first element of a list
        if (i == 0)
          ops.push_back(OpTupleSeparator);
      }
      ops.push_back(OpPack);
      ops.push_back(count);
      ++packIndex;
      break;
    }
    case GenericParamKind::Value: {
      auto value = argument.getValue();
      if (value < 0) {
        // The magnitude of the least value doesn't fit in the same type, which is why it is unsigned
        ops.push_back(OpNegativeInteger);
        ops.push_back(0 - (uintptr_t)value);
      } else {
        ops.push_back(OpInteger);
        ops.push_back((uintptr_t)value);
      }
      break;
    }
    default:
      decline("a generic parameter of a kind that isn't known");
    }
    ++index;
  }

  /// Where the next argument is in the generic parameters of the type that is being made
  unsigned argumentIndex = 0;
  /// Which of the parameters that are packs is next
  unsigned packIndex = 0;
  /// The lengths of the shape classes of the type that is being made
  const void *const *shapeCounts = nullptr;

  /// A nominal type: its context, with the generic arguments that its metadata has
  void walkNominal(const Metadata *type) {
    const TypeContextDescriptor *description;
    switch (type->getKind()) {
    case MetadataKind::Class: {
      auto classType = static_cast<const ClassMetadata *>(type);
      if (!classType->isTypeMetadata())
        return decline("a class that isn't Swift");
#if SWIFT_OBJC_INTEROP
      while (classType->isArtificialSubclass())
        classType = classType->Superclass;
#endif
      description = classType->getDescription();
      break;
    }
    case MetadataKind::Enum:
    case MetadataKind::Optional:
      description = static_cast<const EnumMetadata *>(type)->Description;
      break;
    case MetadataKind::Struct:
      description = static_cast<const StructMetadata *>(type)->Description;
      break;
    case MetadataKind::ForeignClass:
      description = static_cast<const ForeignClassMetadata *>(type)->Description;
      break;
    case MetadataKind::ForeignReferenceType:
      description = static_cast<const ForeignReferenceTypeMetadata *>(type)->Description;
      break;
    default:
      return decline("a kind of type that isn't a nominal one");
    }

    llvm::SmallVector<MetadataPackOrValue, 8> arguments;
    const void *const *shapes = nullptr;
    if (description->isGeneric()) {
      auto genericArgs = description->getGenericArguments(type);
      auto generics = description->getGenericContext();
      auto packHeader = generics->getGenericPackShapeHeader();
      // Each parameter has to have an argument of its own: one that is the same as another or a type is written in
      // another way, which this doesn't do
      unsigned keys = 0;
      for (auto param : generics->getGenericParams()) {
        if (!param.hasKeyArgument())
          return decline("a generic parameter that has no key argument");
        ++keys;
      }
      auto written = reinterpret_cast<const void *const *>(genericArgs + packHeader.NumShapeClasses);
      for (unsigned i = 0; i < keys; ++i)
        arguments.push_back(MetadataPackOrValue(written[i]));
      shapes = reinterpret_cast<const void *const *>(genericArgs);
    }
    // The arguments are for the parameters of this type, which has those of the types that it is in
    auto savedIndex = argumentIndex, savedPack = packIndex;
    auto savedShapes = shapeCounts;
    argumentIndex = 0;
    packIndex = 0;
    shapeCounts = shapes;
    walkContext(description, arguments);
    argumentIndex = savedIndex;
    packIndex = savedPack;
    shapeCounts = savedShapes;
  }

  /// The operations for the type that the metadata is of
  void walkType(const Metadata *type) {
    switch (type->getKind()) {
    case MetadataKind::Class:
    case MetadataKind::Enum:
    case MetadataKind::Optional:
    case MetadataKind::Struct:
    case MetadataKind::ForeignClass:
    case MetadataKind::ForeignReferenceType:
      return walkNominal(type);
    case MetadataKind::ObjCClassWrapper: {
#if SWIFT_OBJC_INTEROP
      auto wrapper = static_cast<const ObjCClassWrapperMetadata *>(type);
      ops.push_back(OpModule);
      name(MANGLING_MODULE_OBJC);
      ops.push_back(OpNominal);
      ops.push_back(0);
      ops.push_back(0);
      cname(class_getName(wrapper->getObjCClassObject()));
      return;
#else
      return decline("no Objective-C");
#endif
    }
    case MetadataKind::Existential: {
      auto existential = static_cast<const ExistentialTypeMetadata *>(type);
      auto protocols = existential->getProtocols();
      bool first = true;
      for (auto protocol : protocols) {
        if (protocol.isObjC())
          return decline("an Objective-C protocol");
        walkContext(protocol.getSwiftProtocol(), {});
        if (!ok)
          return;
        // The `_` that is after the first protocol of a list
        if (first)
          ops.push_back(OpTupleSeparator);
        first = false;
      }
      uintptr_t kind = 0;
      if (auto superclass = existential->getSuperclassConstraint()) {
        walk(superclass);
        kind = 2;
      } else if (existential->isClassBounded()) {
        // If a protocol implies the constraint it isn't written
        bool implied = false;
        for (auto protocol : protocols)
          if (protocol.getClassConstraint() == ProtocolClassConstraint::Class)
            implied = true;
        if (!implied)
          kind = 1;
      }
      ops.push_back(OpComposition);
      ops.push_back(protocols.size());
      ops.push_back(kind);
      return;
    }
    case MetadataKind::ExtendedExistential:
      return decline("an extended existential");
    case MetadataKind::ExistentialMetatype: {
      auto metatype = static_cast<const ExistentialMetatypeMetadata *>(type);
      walk(metatype->InstanceType);
      ops.push_back(OpExistentialMetatype);
      return;
    }
    case MetadataKind::Metatype: {
      auto metatype = static_cast<const MetatypeMetadata *>(type);
      walk(metatype->InstanceType);
      ops.push_back(OpMetatype);
      return;
    }
    case MetadataKind::Tuple: {
      auto tuple = static_cast<const TupleTypeMetadata *>(type);
      // A label is up to the next space, and there is none if it is empty
      auto nextLabel = [](const char *&labels, const char *&start, size_t &length) {
        start = nullptr;
        length = 0;
        if (labels) {
          if (const char *space = strchr(labels, ' ')) {
            if (labels != space)
              start = labels, length = space - labels;
            labels = space + 1;
          }
        }
      };
      const char *labels = tuple->Labels;
      ops.push_back(OpTupleBegin);
      for (unsigned i = 0, e = tuple->NumElements; i < e; ++i) {
        walk(tuple->getElement(i).Type);
        const char *start;
        size_t length;
        nextLabel(labels, start, length);
        if (start) {
          ops.push_back(OpTupleLabel);
          ops.push_back(reinterpret_cast<uintptr_t>(start));
          ops.push_back(length);
        }
        ops.push_back(OpTupleElement);
        if (i == 0)
          ops.push_back(OpTupleSeparator);
      }
      ops.push_back(OpTuple);
      ops.push_back(tuple->NumElements);
      labels = tuple->Labels;
      for (unsigned i = 0, e = tuple->NumElements; i < e; ++i) {
        const char *start;
        size_t length;
        nextLabel(labels, start, length);
        ops.push_back(reinterpret_cast<uintptr_t>(start));
        ops.push_back(length);
        ops.push_back(0);
      }
      return;
    }
    case MetadataKind::Function:
      return walkFunction(static_cast<const FunctionTypeMetadata *>(type));
    case MetadataKind::HeapLocalVariable:
    case MetadataKind::HeapGenericLocalVariable:
    case MetadataKind::ErrorObject:
      return decline("a kind of metadata that isn't a type");
    default: {
      // A builtin type
#define BUILTIN_TYPE(Symbol, Name)                                                                 \
  if (type == &METADATA_SYM(Symbol).base)                                                          \
    return builtin(Name);
#if !SWIFT_STDLIB_ENABLE_VECTOR_TYPES
#define BUILTIN_VECTOR_TYPE(ElementSymbol, ElementName, Width)
#endif
#include "swift/Runtime/BuiltinTypes.def"
      return decline("an opaque type that isn't builtin");
    }
    }
  }

  /// A function type: the types of its parameters, its result and, if it has them, the type that it throws and its
  /// global actor, and then its flags
  void walkFunction(const FunctionTypeMetadata *function) {
    uintptr_t flags;
    switch (function->getConvention()) {
    case FunctionMetadataConvention::Swift:
      if (!function->isEscaping())
        flags = 1;
      else if (function->hasExtendedFlags())
        switch (function->getExtendedFlags().getExecutionSemantics()) {
        case FunctionMetadataExecutionSemantics::None: flags = 0; break;
        case FunctionMetadataExecutionSemantics::AtMostOnce: flags = 6; break;
        case FunctionMetadataExecutionSemantics::Once: flags = 5; break;
        default: flags = 0; break;
        }
      else
        flags = 0;
      break;
    case FunctionMetadataConvention::Block: flags = 2; break;
    case FunctionMetadataConvention::CFunctionPointer: flags = 3; break;
    case FunctionMetadataConvention::Thin: flags = 4; break;
    default: return decline("a function convention that isn't known");
    }
    llvm::SmallVector<uintptr_t, 8> parameterFlags;
    for (unsigned i = 0, e = function->getNumParameters(); i < e; ++i) {
      auto parameterFlag = function->getParameterFlags(i);
      uintptr_t bits = 0;
      if (parameterFlag.isNoDerivative())
        bits |= 1;
      switch (parameterFlag.getOwnership()) {
      case ParameterOwnership::Default: break;
      case ParameterOwnership::InOut: bits |= 1 << 1; break;
      case ParameterOwnership::Shared: bits |= 2 << 1; break;
      case ParameterOwnership::Owned: bits |= 3 << 1; break;
      }
      if (parameterFlag.isIsolated())
        bits |= 1 << 3;
      if (parameterFlag.isSending())
        bits |= 1 << 4;
      if (parameterFlag.isVariadic())
        bits |= 1 << 5;
      parameterFlags.push_back(bits);
    }
    if (function->getExtendedFlags().hasSendingResult())
      flags |= 1 << 5;
    const Metadata *thrown = nullptr, *actor = nullptr;
    if (function->hasGlobalActor()) {
      flags |= 3 << 11;
      actor = function->getGlobalActor();
    } else if (function->getExtendedFlags().isIsolatedAny()) {
      flags |= 1 << 11;
    } else if (function->getExtendedFlags().isNonisolatedNonsending()) {
      flags |= 2 << 11;
    }
    switch (function->getDifferentiabilityKind().Value) {
    case FunctionMetadataDifferentiabilityKind::NonDifferentiable: break;
    case FunctionMetadataDifferentiabilityKind::Forward: flags |= 1 << 8; break;
    case FunctionMetadataDifferentiabilityKind::Reverse: flags |= 2 << 8; break;
    case FunctionMetadataDifferentiabilityKind::Normal: flags |= 3 << 8; break;
    case FunctionMetadataDifferentiabilityKind::Linear: flags |= 4 << 8; break;
    }
    if (function->isThrowing()) {
      if (auto error = function->getThrownError()) {
        flags |= 2 << 6;
        thrown = error;
      } else {
        flags |= 1 << 6;
      }
    }
    if (function->isSendable())
      flags |= 1 << 4;
    if (function->isAsync())
      flags |= 1 << 3;
    auto result = function->ResultType;
    bool emptyResult = result->getKind() == MetadataKind::Tuple &&
                       static_cast<const TupleTypeMetadata *>(result)->NumElements == 0;
    bool wrapped = parametersAreATuple(
        parameterFlags,
        function->getNumParameters() >= 1 && function->getParameter(0)->getKind() == MetadataKind::Tuple);
    functionOps(
        flags, parameterFlags, wrapped,
        [&] {
          if (emptyResult)
            ops.push_back(OpEmptyResult);
          else
            walk(result);
        },
        [&](unsigned i) { walk(function->getParameter(i)); }, [&] { walk(thrown); }, [&] { walk(actor); });
  }
};
} // namespace

bool swift::_swift_generatedMangledNameOfMetadata(const Metadata *type, std::string &name,
                                                  const char **why) {
  GeneratedWalker walker;
  walker.walk(type);
  if (why)
    *why = walker.why;
  if (!walker.ok || walker.ops.empty())
    return false;
  char buffer[256];
  auto length = writeGeneratedName(walker.ops.data(), walker.ops.size(), buffer, sizeof(buffer));
  if (length < 0) {
    if (why)
      *why = "the writer";
    return false;
  }
  if ((size_t)length <= sizeof(buffer)) {
    name.assign(buffer, length);
    return true;
  }
  name.resize(length);
  return writeGeneratedName(walker.ops.data(), walker.ops.size(), &name[0], length) == length;
}

// Writes the type that is mangled at `name` in the old mangling, which `GeneratedLegacyClassName.swift` does.  It
// returns how long the text is, which can be more than `capacity`, in which case nothing is written, and -1 for a type
// that the writer of the old mangling can't write.
SWIFT_CC(swift) SWIFT_RUNTIME_STDLIB_INTERNAL
intptr_t _swift_generatedLegacyTypeName(const uint8_t *name, size_t length, uint8_t *output, size_t capacity);

bool swift::_swift_generatedLegacyNameOfMetadata(const Metadata *type, std::string &name) {
  std::string mangled;
  if (!_swift_generatedMangledNameOfMetadata(type, mangled, nullptr))
    return false;
  char buffer[256];
  auto length = _swift_generatedLegacyTypeName(reinterpret_cast<const uint8_t *>(mangled.data()), mangled.size(),
                                               reinterpret_cast<uint8_t *>(buffer), sizeof(buffer));
  if (length < 0)
    return false;
  if ((size_t)length <= sizeof(buffer)) {
    name.assign(buffer, length);
    return true;
  }
  name.resize(length);
  return _swift_generatedLegacyTypeName(reinterpret_cast<const uint8_t *>(mangled.data()), mangled.size(),
                                        reinterpret_cast<uint8_t *>(&name[0]), length) == length;
}
#endif

#if SWIFT_STDLIB_USE_GENERATED_DEMANGLER
// The demangler that is generated from the grammar of the mangling, which is
// written in Swift, in `GeneratedDemanglerEntryPoint.swift`.  It writes the
// text of the symbol into the output buffer as `snprintf` does: it returns how
// long the text is, which can be more than the capacity, and then what is
// written is as much of the start as fits, up to the last whole character.
// With no output buffer it only measures the text.  It returns -1 if it can't
// make text of the name.
SWIFT_CC(swift) SWIFT_RUNTIME_STDLIB_INTERNAL
intptr_t _swift_generatedDemangleSymbol(const char *name, size_t length,
                                       char *output, size_t capacity,
                                       uint32_t flags, const char *hiding,
                                       size_t hidingLength, size_t *written);

// The bits of the flags that it takes.
enum : uint32_t {
  GeneratedSimplified = 1 << 0,
  GeneratedSugar = 1 << 1,
  GeneratedHideStdlibModule = 1 << 2,
  GeneratedHideObjCModule = 1 << 3,
  GeneratedHideDebuggerModule = 1 << 4,
  GeneratedHideLocalNameContexts = 1 << 5,
  GeneratedHideClosureSignature = 1 << 6,
  GeneratedShowModuleNames = 1 << 7,
  GeneratedHideContexts = 1 << 8,
  GeneratedHidePrivateDiscriminators = 1 << 9,
};

/// The flags to give `_swift_generatedDemangleSymbol` to ask for what `options` ask for, if it can
/// do that: every option that it doesn't have has to be as it is by default, or as it is in the
/// simplified options, which it has as one.
static bool generatedDemanglerFlags(const Demangle::DemangleOptions &options,
                                    uint32_t &flags) {
  using Options = Demangle::DemangleOptions;
  // `ignoringContexts` leaves out the two that it has flags for: whether the contexts of a name are written, and the
  // discriminators of the names that are private
  auto sameOtherwise = [&](const Options &other, bool ignoringContexts = false) {
    return (ignoringContexts || (options.QualifyEntities == other.QualifyEntities &&
                                 options.ShowPrivateDiscriminators == other.ShowPrivateDiscriminators)) &&
           options.DisplayExtensionContexts == other.DisplayExtensionContexts &&
           options.DisplayUnmangledSuffix == other.DisplayUnmangledSuffix &&
           options.DisplayModuleNames == other.DisplayModuleNames &&
           options.DisplayGenericSpecializations ==
               other.DisplayGenericSpecializations &&
           options.DisplayProtocolConformances ==
               other.DisplayProtocolConformances &&
           options.DisplayWhereClauses == other.DisplayWhereClauses &&
           options.DisplayEntityTypes == other.DisplayEntityTypes &&
           options.ShortenPartialApply == other.ShortenPartialApply &&
           options.ShortenThunk == other.ShortenThunk &&
           options.ShortenValueWitness == other.ShortenValueWitness &&
           options.ShortenArchetype == other.ShortenArchetype &&
           options.ShowFunctionArgumentTypes ==
               other.ShowFunctionArgumentTypes &&
           options.PrintForTypeName == other.PrintForTypeName &&
           options.ShowAsyncResumePartial == other.ShowAsyncResumePartial;
  };
  auto sameModules = [&](const Options &other) {
    return options.DisplayStdlibModule == other.DisplayStdlibModule &&
           options.DisplayObjCModule == other.DisplayObjCModule &&
           options.DisplayDebuggerGeneratedModule ==
               other.DisplayDebuggerGeneratedModule &&
           options.DisplayLocalNameContexts == other.DisplayLocalNameContexts &&
           options.ShowClosureSignature == other.ShowClosureSignature &&
           options.HidingCurrentModule.empty();
  };

  // Its simplified options write sugar, as the compiler's do
  if (options.SynthesizeSugarOnTypes &&
      sameOtherwise(Options::SimplifiedUIDemangleOptions()) &&
      sameModules(Options::SimplifiedUIDemangleOptions())) {
    flags = GeneratedSimplified;
    return true;
  }
  // The same with the names of the modules, which its simplified text leaves out
  {
    auto simplifiedWithModules = Options::SimplifiedUIDemangleOptions();
    simplifiedWithModules.DisplayModuleNames = true;
    if (options.SynthesizeSugarOnTypes && sameOtherwise(simplifiedWithModules) &&
        sameModules(Options::SimplifiedUIDemangleOptions())) {
      flags = GeneratedSimplified | GeneratedShowModuleNames;
      return true;
    }
  }
  if (!sameOtherwise(Options(), /*ignoringContexts*/ true))
    return false;
  flags = 0;
  if (!options.QualifyEntities)
    flags |= GeneratedHideContexts;
  if (!options.ShowPrivateDiscriminators)
    flags |= GeneratedHidePrivateDiscriminators;
  if (options.SynthesizeSugarOnTypes)
    flags |= GeneratedSugar;
  if (!options.DisplayStdlibModule)
    flags |= GeneratedHideStdlibModule;
  if (!options.DisplayObjCModule)
    flags |= GeneratedHideObjCModule;
  if (!options.DisplayDebuggerGeneratedModule)
    flags |= GeneratedHideDebuggerModule;
  if (!options.DisplayLocalNameContexts)
    flags |= GeneratedHideLocalNameContexts;
  if (!options.ShowClosureSignature)
    flags |= GeneratedHideClosureSignature;
  return true;
}
#endif

#if SWIFT_STDLIB_USE_GENERATED_DEMANGLER
/// Demangles `name` with the demangler that is generated from the grammar, into `buffer`, which
/// has room for `capacity` bytes, and says how long the text is, which can be more than that,
/// in which case `written` says how much of it is in the buffer.  It says -1 if that demangler
/// can't make text of the name, and -3 if it doesn't have the options, so that it isn't the one
/// to use.
static intptr_t generatedDemangleInto(llvm::StringRef name,
                                      const Demangle::DemangleOptions &options,
                                      char *buffer, size_t capacity,
                                      size_t *written) {
  uint32_t flags = 0;
  if (!generatedDemanglerFlags(options, flags))
    return -3;
  return _swift_generatedDemangleSymbol(name.data(), name.size(), buffer,
                                        capacity, flags,
                                        options.HidingCurrentModule.data(),
                                        options.HidingCurrentModule.size(),
                                        written);
}

bool swift::_swift_generatedTypeNameOfMetadata(const Metadata *type, bool qualified, std::string &result,
                                               const char **why) {
  // What the printer is given for the name of a type
  Demangle::DemangleOptions options;
  options.QualifyEntities = qualified;
  if (!qualified)
    options.ShowPrivateDiscriminators = false;
  uint32_t flags;
  if (!generatedDemanglerFlags(options, flags)) {
    if (why)
      *why = "the options";
    return false;
  }
  std::string mangled;
  if (!_swift_generatedMangledNameOfMetadata(type, mangled, why))
    return false;
  // A type, as the symbol that has only it
  std::string symbol = "$s" + mangled + "D";
  char buffer[512];
  size_t written = 0;
  auto length = generatedDemangleInto(symbol, options, buffer, sizeof(buffer), &written);
  if (length < 0) {
    if (why)
      *why = "the demangler";
    return false;
  }
  if ((size_t)length <= sizeof(buffer)) {
    result.assign(buffer, length);
    return true;
  }
  result.resize(length);
  written = 0;
  return generatedDemangleInto(symbol, options, &result[0], length, &written) == length;
}
#endif

namespace {
/// The text of a demangled symbol, which `demangleSymbolForRuntime` describes the making of.
/// It is in a buffer on the stack, or one that is made for it if it is too big for that, so
/// that nothing needs to be copied before it is used, unless the other demangler made it.
class DemangledText {
#if SWIFT_STDLIB_USE_GENERATED_DEMANGLER
  char stackBuffer[2048];
  std::unique_ptr<char[]> heapBuffer;
#endif
  std::string string;
  const char *text = nullptr;
  size_t size = 0;

public:
  /// Demangles `name`, with the generated demangler first if it is built, and then with the other
  /// one.  A name that the generated demangler fails on is kept as it is if there is no fallback.
  DemangledText(llvm::StringRef name, const Demangle::DemangleOptions &options) {
#if SWIFT_STDLIB_USE_GENERATED_DEMANGLER
    size_t written = 0;
    intptr_t length = generatedDemangleInto(name, options, stackBuffer,
                                            sizeof(stackBuffer), &written);
    if (length > static_cast<intptr_t>(sizeof(stackBuffer))) {
      // It says how long the text is, so there is room for all of it this time
      heapBuffer.reset(new char[length]);
      intptr_t again = generatedDemangleInto(name, options, heapBuffer.get(),
                                             length, &written);
      if (again == length) {
        text = heapBuffer.get();
        size = length;
        return;
      }
      length = -1;
    } else if (length >= 0) {
      text = stackBuffer;
      size = length;
      return;
    }
    if (length != -3) {
#ifndef SWIFT_STDLIB_GENERATED_DEMANGLER_FALLBACK
      string = name.str();
      text = string.data();
      size = string.size();
      return;
#endif
    }
#endif
    string = Demangle::demangleSymbolAsString(name, options);
    text = string.data();
    size = string.size();
  }

  DemangledText(const DemangledText &) = delete;
  DemangledText &operator=(const DemangledText &) = delete;

  /// The text, which is not null-terminated.
  const char *data() const { return text; }
  /// The number of bytes in the text.
  size_t length() const { return size; }
};
} // namespace

/// Demangles a symbol to text, as `Demangle::demangleSymbolAsString` does
/// with the options.  The demangler that is generated from the grammar is used
/// for the name if the runtime is built with it, and it has the options.  The
/// other demangler is used if it fails, unless the runtime is built without
/// that, and then a name that it can't make text of is returned as it is, as
/// the other one returns it.
std::string swift::demangleSymbolForRuntime(
    llvm::StringRef name, const Demangle::DemangleOptions &options) {
  DemangledText text(name, options);
  return std::string(text.data(), text.length());
}

// NB: This function is not used directly in the Swift codebase, but is
// exported for Xcode support and is used by the sanitizers. Please coordinate
// before changing.
//
/// Demangles a Swift symbol name.
///
/// \param mangledName is the symbol name that needs to be demangled.
/// \param mangledNameLength is the length of the string that should be
/// demangled.
/// \param outputBuffer is the user provided buffer where the demangled name
/// will be placed. If nullptr, a new buffer will be malloced. In that case,
/// the user of this API is responsible for freeing the returned buffer.
/// \param outputBufferSize is the size of the output buffer. If the demangled
/// name does not fit into the outputBuffer, the output will be truncated and
/// the size will be updated, indicating how large the buffer should be.
/// \param flags can be used to select the demangling style. TODO: We should
//// define what these will be.
/// \returns the demangled name. Returns nullptr if the input String is not a
/// Swift mangled name.
SWIFT_RUNTIME_EXPORT
char *swift_demangle(const char *mangledName,
                     size_t mangledNameLength,
                     char *outputBuffer,
                     size_t *outputBufferSize,
                     uint32_t flags) {
  if (flags != 0) {
    swift::fatalError(0, "Only 'flags' value of '0' is currently supported.");
  }
  if (outputBuffer != nullptr && outputBufferSize == nullptr) {
    swift::fatalError(0, "'outputBuffer' is passed but the size is 'nullptr'.");
  }

  // Check if we are dealing with Swift mangled name, otherwise, don't try
  // to demangle and send indication to the user.
  if (!Demangle::isSwiftSymbol(mangledName))
    return nullptr; // Not a mangled name

#if !SWIFT_STDLIB_HAS_TYPE_PRINTING
  return nullptr;
#else
  // Demangle the name.
  auto options = Demangle::DemangleOptions();
  options.DisplayDebuggerGeneratedModule = false;
  llvm::StringRef name(mangledName, mangledNameLength);

#if SWIFT_STDLIB_USE_GENERATED_DEMANGLER
  // The generated demangler can write into the provided buffer, and truncate the text
  // if it doesn't fit, and say how long all of it is
  if (outputBuffer != nullptr && *outputBufferSize != 0) {
    size_t written = 0;
    intptr_t length = generatedDemangleInto(name, options, outputBuffer,
                                            *outputBufferSize - 1, &written);
    if (length >= 0) {
      outputBuffer[written] = '\0';
      // Indicate a failure if the result did not fit and was truncated
      // by setting the required outputBufferSize.
      if (*outputBufferSize < static_cast<size_t>(length) + 1)
        *outputBufferSize = length + 1;
      return outputBuffer;
    }
  }
#endif

  DemangledText result(name, options);

  // If the output buffer is not provided, malloc memory ourselves.
  if (outputBuffer == nullptr || *outputBufferSize == 0) {
    char *copy = static_cast<char *>(::malloc(result.length() + 1));
    if (copy) {
      ::memcpy(copy, result.data(), result.length());
      copy[result.length()] = '\0';
    }
    return copy;
  }

  // Copy into the provided buffer, truncated if it doesn't fit.
  size_t toCopy = std::min(*outputBufferSize - 1, result.length());
  ::memcpy(outputBuffer, result.data(), toCopy);
  outputBuffer[toCopy] = '\0';

  // Indicate a failure if the result did not fit and was truncated
  // by setting the required outputBufferSize.
  if (*outputBufferSize < result.length() + 1) {
    *outputBufferSize = result.length() + 1;
  }

  return outputBuffer;
#endif
}

namespace swift {
  namespace runtime {

    static bool isUTF8CodePointContinuationByte(unsigned char byte) {
      return (byte & 0b11000000) == 0b10000000;
    }

    // Demangle entry point for backtrace and public demangle() Swift API.
    SWIFT_RUNTIME_STDLIB_SPI size_t
    _swift_runtime_demangle(const char *mangledName,
                            size_t mangledNameLength,
                            char *outputBuffer,
                            size_t *outputBufferSize,
                            size_t flags) {
      assert(outputBuffer != nullptr);
      assert(outputBufferSize != nullptr);

      if (!mangledName || mangledNameLength == 0) {
        *outputBufferSize = 0;
        return 0;
      }
      if (flags > 0) {
        *outputBufferSize = 0;
        return 0; // ignore not supported flags
      }

      llvm::StringRef name = llvm::StringRef(mangledName, mangledNameLength);
      if (Demangle::isSwiftSymbol(name)) {
        // Determine demangling/formatting options:
        auto options = DemangleOptions();

#if SWIFT_STDLIB_USE_GENERATED_DEMANGLER
        // The generated demangler can write into the provided buffer, and cut
        // the text, between characters, if it doesn't fit
        size_t written = 0;
        intptr_t length = generatedDemangleInto(name, options, outputBuffer,
                                                *outputBufferSize, &written);
        if (length >= 0) {
          *outputBufferSize = written;
          return length;
        }
#endif

        DemangledText result(name, options);
        size_t toCopy = std::min(*outputBufferSize, result.length());

        // Are we accidentally cutting of an UTF8 codepoint in the middle?
        // there may be up to 4 continuations of a codepoint so we need to see if we're cutting off in the middle,
        // and if so, back out until we find the actual non-continuation byte.
        while (toCopy > 0 &&
               toCopy < result.length() &&
               isUTF8CodePointContinuationByte(result.data()[toCopy])) {
          // we're in the middle of an utf8 scalar, and would overwrite it with a null terminator resulting in a truncated UTF8-scalar.
          // don't do that, and instead truncate further back
          toCopy -= 1;
        }

        ::memcpy(outputBuffer, result.data(), toCopy);
        *outputBufferSize = toCopy; // indicate how many bytes were written

        // we return the total size of the result, even if we wrote less'
        // this is how we can detect truncation
        return result.length();
      }

      // We could attempt to demangle C++ symbols here, but we choose not to support this in Runtime.demangle(...)

      *outputBufferSize = 0; // indicate we did not write to buffer
      return 0; // we don't know how many bytes we'd need, the symbol was invalid to begin with
    }

    SWIFT_RUNTIME_STDLIB_SPI char *
    _swift_runtime_demangle_allocate(const char *mangledName,
                                    size_t mangledNameLength,
                                    size_t *outputSize,
                                    size_t flags) {
      if (!mangledName || !outputSize)
        return nullptr;
      if (flags > 0)
        return nullptr; // ignore not supported flags

      llvm::StringRef name = llvm::StringRef(mangledName, mangledNameLength);
      if (Demangle::isSwiftSymbol(name)) {
        // Determine demangling/formatting options:
        auto options = DemangleOptions();
        DemangledText result(name, options);

        // we allocate the buffer for the result; truncation cannot happen in this case.
        auto totalLength = result.length();
        auto outputBuffer = (char *)::malloc(totalLength);
        if (!outputBuffer) {
          // malloc could have failed, let's handle it gracefully
          *outputSize = 0;
          return nullptr;
        }

        ::memcpy(outputBuffer, result.data(), totalLength);
        *outputSize = totalLength;
        return outputBuffer;
      }

      // We could attempt to demangle C++ symbols here, but we choose not to support this in Runtime.demangle(...)
      return nullptr;
    }

  } // namespace runtime
} // namespace swift
