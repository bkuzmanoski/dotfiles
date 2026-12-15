import Foundation

struct PrivateFramework {
  enum Error: Swift.Error, LocalizedError {
    case failedToLoadFramework(name: String, reason: String?)
    case missingSymbol(name: String)
    case missingClass(name: String)
    case missingMethod(className: String, selector: String)

    var errorDescription: String? {
      switch self {
      case .failedToLoadFramework(let name, let reason):
        "Failed to load the \(name) framework\(reason.map { ": \($0)" } ?? ".")"

      case .missingSymbol(let name):
        "Missing symbol: \(name)"

      case .missingClass(let name):
        "Missing Objective-C class: \(name)"

      case .missingMethod(let className, let selector):
        "Missing Objective-C method: \(className).\(selector)"
      }
    }
  }

  private let handle: UnsafeMutableRawPointer

  init(named name: String) throws(Error) {
    guard let handle = dlopen("/System/Library/PrivateFrameworks/\(name).framework/\(name)", RTLD_LAZY) else {
      throw .failedToLoadFramework(name: name, reason: dlerror().map { String(cString: $0) })
    }

    self.handle = handle
  }

  func symbol<Symbol>(named name: String) throws(Error) -> Symbol {
    return unsafeBitCast(try address(ofSymbolNamed: name), to: Symbol.self)
  }

  func constant<Value>(named name: String) throws(Error) -> Value {
    return try address(ofSymbolNamed: name).load(as: Value.self)
  }

  func objcClass(named name: String) throws(Error) -> AnyClass {
    guard let objcClass = NSClassFromString(name) else {
      throw .missingClass(name: name)
    }

    return objcClass
  }

  func classMethod<Implementation>(
    named selectorName: String,
    on objcClass: AnyClass
  ) throws(Error) -> (selector: Selector, implementation: Implementation) {
    let selector = NSSelectorFromString(selectorName)

    guard let method = class_getClassMethod(objcClass, selector) else {
      throw .missingMethod(className: NSStringFromClass(objcClass), selector: selectorName)
    }

    return (selector, unsafeBitCast(method_getImplementation(method), to: Implementation.self))
  }

  func instanceMethod<Implementation>(
    named selectorName: String,
    on objcClass: AnyClass
  ) throws(Error) -> (selector: Selector, implementation: Implementation) {
    let selector = NSSelectorFromString(selectorName)

    guard let method = class_getInstanceMethod(objcClass, selector) else {
      throw .missingMethod(className: NSStringFromClass(objcClass), selector: selectorName)
    }

    return (selector, unsafeBitCast(method_getImplementation(method), to: Implementation.self))
  }

  private func address(ofSymbolNamed name: String) throws(Error) -> UnsafeMutableRawPointer {
    guard let address = dlsym(handle, name) else {
      throw .missingSymbol(name: name)
    }

    return address
  }
}
