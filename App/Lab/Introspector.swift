import CoreGraphics
import Foundation
import MachO
import ObjectiveC

/// Reads instance variables straight out of live objects, without calling any
/// of their methods, and follows object references into the system's Picture
/// in Picture classes.
enum Introspector {
    static let followedPrefixes = [
        "PG", "AVPictureInPicture", "_AVPictureInPicture", "__AVPictureInPicture",
        "_UIHostedWindow", "FBSScene", "FBSSceneSettings", "UIApplicationSceneSettings",
        "_UISceneHosting", "_UIContextBinder", "CAContext",
    ]

    static func isFollowed(_ cls: AnyClass) -> Bool {
        let name = NSStringFromClass(cls)
        return followedPrefixes.contains { name.hasPrefix($0) }
    }

    /// Flat map of `path.ivar` to a printable value for every root and every
    /// followed object reachable from it.
    static func snapshot(roots: [(String, AnyObject)], maxDepth: Int = 4) -> [String: String] {
        var out: [String: String] = [:]
        var seen = Set<ObjectIdentifier>()
        for (label, object) in roots {
            walk(object, path: label, depth: maxDepth, out: &out, seen: &seen)
        }
        return out
    }

    /// Object held in the named instance variable, searching the class chain.
    static func ivar(named name: String, of object: AnyObject) -> AnyObject? {
        var current: AnyClass? = object_getClass(object)
        while let cls = current {
            if let ivar = class_getInstanceVariable(cls, name),
                let type = ivar_getTypeEncoding(ivar), String(cString: type).hasPrefix("@")
            {
                return object_getIvar(object, ivar) as AnyObject?
            }
            current = class_getSuperclass(cls)
        }
        return nil
    }

    /// First object of the named class reachable from the root through
    /// instance variables of followed classes.
    static func find(className: String, from root: AnyObject, maxDepth: Int = 5) -> AnyObject? {
        var seen = Set<ObjectIdentifier>()
        return search(root, className: className, depth: maxDepth, seen: &seen)
    }

    private static func search(
        _ object: AnyObject, className: String, depth: Int, seen: inout Set<ObjectIdentifier>
    ) -> AnyObject? {
        guard let objectClass = object_getClass(object) else { return nil }
        if NSStringFromClass(objectClass) == className { return object }
        let id = ObjectIdentifier(object)
        guard depth > 0, !seen.contains(id), seen.count < 200 else { return nil }
        seen.insert(id)

        var current: AnyClass? = objectClass
        while let cls = current, cls != NSObject.self {
            var count: UInt32 = 0
            if let ivars = class_copyIvarList(cls, &count) {
                defer { free(ivars) }
                for index in 0..<Int(count) {
                    guard let typePtr = ivar_getTypeEncoding(ivars[index]) else { continue }
                    let type = String(cString: typePtr)
                    guard type.hasPrefix("@"), !type.hasPrefix("@?"),
                        let value = object_getIvar(object, ivars[index]) as AnyObject?,
                        let valueClass = object_getClass(value)
                    else { continue }
                    if NSStringFromClass(valueClass) == className { return value }
                    if isFollowed(valueClass),
                        let found = search(value, className: className, depth: depth - 1, seen: &seen)
                    {
                        return found
                    }
                }
            }
            current = class_getSuperclass(cls)
        }
        return nil
    }

    private static func walk(
        _ object: AnyObject, path: String, depth: Int,
        out: inout [String: String], seen: inout Set<ObjectIdentifier>
    ) {
        let id = ObjectIdentifier(object)
        guard !seen.contains(id), seen.count < 80 else { return }
        seen.insert(id)

        let base = Unmanaged.passUnretained(object).toOpaque()
        var current: AnyClass? = object_getClass(object)
        while let cls = current, cls != NSObject.self {
            var count: UInt32 = 0
            if let ivars = class_copyIvarList(cls, &count) {
                for index in 0..<Int(count) {
                    let ivar = ivars[index]
                    guard let namePtr = ivar_getName(ivar), let typePtr = ivar_getTypeEncoding(ivar) else { continue }
                    let name = String(cString: namePtr)
                    let type = String(cString: typePtr)
                    let key = "\(path).\(name)"
                    let pointer = base + ivar_getOffset(ivar)

                    if type.hasPrefix("@") {
                        if type.hasPrefix("@?") { continue }
                        guard let value = object_getIvar(object, ivar) as AnyObject? else {
                            out[key] = "nil"
                            continue
                        }
                        record(value, key: key, depth: depth, out: &out, seen: &seen)
                    } else if let text = scalar(type: type, at: pointer) {
                        out[key] = text
                    }
                }
                free(ivars)
            }
            current = class_getSuperclass(cls)
        }
    }

    private static func record(
        _ value: AnyObject, key: String, depth: Int,
        out: inout [String: String], seen: inout Set<ObjectIdentifier>
    ) {
        if value is NSNumber || value is NSString || value is NSValue {
            out[key] = String(describing: value)
            return
        }
        if let array = value as? NSArray {
            out[key] = "array(\(array.count))"
            for (index, element) in array.enumerated().prefix(4) {
                let item = element as AnyObject
                if depth > 0, let cls = object_getClass(item), isFollowed(cls) {
                    walk(item, path: "\(key)[\(index)]", depth: depth - 1, out: &out, seen: &seen)
                }
            }
            return
        }
        guard let cls = object_getClass(value) else { return }
        out[key] = "<\(NSStringFromClass(cls))>"
        if depth > 0, isFollowed(cls) {
            walk(value, path: key, depth: depth - 1, out: &out, seen: &seen)
        }
    }

    private static func scalar(type: String, at pointer: UnsafeMutableRawPointer) -> String? {
        switch type {
        case "B": return String(pointer.loadUnaligned(as: Bool.self))
        case "c": return String(pointer.loadUnaligned(as: Int8.self))
        case "C": return String(pointer.loadUnaligned(as: UInt8.self))
        case "s": return String(pointer.loadUnaligned(as: Int16.self))
        case "S": return String(pointer.loadUnaligned(as: UInt16.self))
        case "i": return String(pointer.loadUnaligned(as: Int32.self))
        case "I": return String(pointer.loadUnaligned(as: UInt32.self))
        case "q": return String(pointer.loadUnaligned(as: Int64.self))
        case "Q": return String(pointer.loadUnaligned(as: UInt64.self))
        case "f": return String(pointer.loadUnaligned(as: Float.self))
        case "d": return String(pointer.loadUnaligned(as: Double.self))
        default: break
        }
        if type.hasPrefix("{CGRect=") {
            let r = pointer.loadUnaligned(as: CGRect.self)
            return "rect(\(fmt(r.origin.x)), \(fmt(r.origin.y)), \(fmt(r.width)), \(fmt(r.height)))"
        }
        if type.hasPrefix("{CGPoint=") {
            let p = pointer.loadUnaligned(as: CGPoint.self)
            return "point(\(fmt(p.x)), \(fmt(p.y)))"
        }
        if type.hasPrefix("{CGSize=") {
            let s = pointer.loadUnaligned(as: CGSize.self)
            return "size(\(fmt(s.width)), \(fmt(s.height)))"
        }
        if type.hasPrefix("{CGAffineTransform=") {
            let t = pointer.loadUnaligned(as: CGAffineTransform.self)
            return "affine(\(fmt(t.a)), \(fmt(t.b)), \(fmt(t.c)), \(fmt(t.d)), \(fmt(t.tx)), \(fmt(t.ty)))"
        }
        return nil
    }

    private static func fmt(_ value: CGFloat) -> String {
        String(format: "%.1f", Double(value))
    }

    /// Ivars and method names of every loaded class whose name starts with one
    /// of the prefixes.
    static func classDump(prefixes: [String]) -> String {
        var text = ""
        var names: [(String, AnyClass)] = []
        let frameworks = ["/Pegasus", "/AVKit", "/UIKitCore"]
        for imageIndex in 0..<_dyld_image_count() {
            guard let imageName = _dyld_get_image_name(imageIndex) else { continue }
            let path = String(cString: imageName)
            guard frameworks.contains(where: { path.hasSuffix($0) }) else { continue }
            var count: UInt32 = 0
            guard let classNames = objc_copyClassNamesForImage(imageName, &count) else { continue }
            for index in 0..<Int(count) {
                let name = String(cString: classNames[index])
                guard prefixes.contains(where: { name.hasPrefix($0) }), let cls = NSClassFromString(name) else { continue }
                names.append((name, cls))
            }
            free(classNames)
        }

        for (name, cls) in names.sorted(by: { $0.0 < $1.0 }) {
            let parent = class_getSuperclass(cls).map { NSStringFromClass($0) } ?? "-"
            text += "\n@interface \(name) : \(parent)\n"

            var ivarCount: UInt32 = 0
            if let ivars = class_copyIvarList(cls, &ivarCount) {
                for index in 0..<Int(ivarCount) {
                    let ivar = ivars[index]
                    let ivarName = ivar_getName(ivar).map { String(cString: $0) } ?? "?"
                    let ivarType = ivar_getTypeEncoding(ivar).map { String(cString: $0) } ?? "?"
                    text += "  ivar \(ivarName) \(ivarType)\n"
                }
                free(ivars)
            }
            text += methods(of: cls, marker: "-")
            if let meta = object_getClass(cls) {
                text += methods(of: meta, marker: "+")
            }
        }
        return text
    }

    private static func methods(of cls: AnyClass, marker: String) -> String {
        var text = ""
        var count: UInt32 = 0
        guard let list = class_copyMethodList(cls, &count) else { return text }
        for index in 0..<Int(count) {
            let selector = method_getName(list[index])
            let encoding = method_getTypeEncoding(list[index]).map { String(cString: $0) } ?? ""
            text += "  \(marker) \(NSStringFromSelector(selector))  \(encoding)\n"
        }
        free(list)
        return text
    }
}
