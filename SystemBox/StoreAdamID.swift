// StoreID 原版机制:Swift Mirror 递归反射 ProductLockup cell /
// OfferButton 的存储属性,找 AppStoreKitInternal.AdamId 的
// underlyingAdamID。ObjC ivar 递归读不到 Swift struct 字段,
// 故此提取器用 Swift 实现,与原版同机制;只依赖标准库,
// 不 import Foundation/UIKit,主 dylib 仅多链 libswiftCore。
// 返回 adamId(>0),找不到返回 0。入参为对象指针(不转移所有权)。

private func sbxPlausibleAdam(_ v: Int64) -> Bool {
    return v >= 100_000_000 && v <= 20_000_000_000
}

private func sbxAdamFromNumber(_ value: Any) -> Int64 {
    switch value {
    case let v as Int64: return sbxPlausibleAdam(v) ? v : 0
    case let v as Int: return sbxPlausibleAdam(Int64(v)) ? Int64(v) : 0
    case let v as UInt64:
        return v <= 20_000_000_000 && sbxPlausibleAdam(Int64(v)) ? Int64(v) : 0
    case let v as UInt:
        return v <= 20_000_000_000 && sbxPlausibleAdam(Int64(v)) ? Int64(v) : 0
    case let v as Int32: return sbxPlausibleAdam(Int64(v)) ? Int64(v) : 0
    case let v as String:
        if let n = Int64(v), sbxPlausibleAdam(n) { return n }
        return 0
    default:
        return 0
    }
}

// 在 Mirror 树里找 AdamId:类型名含 AdamId 的 struct/class,
// 取其 underlyingAdamID 子字段;或标签含 adam 的数值字段。
// visited 以类实例 ObjectIdentifier 防环,深度上限防爆炸;
// 跳过 UIView/UIViewController 子树(原版只反射 cell 本体与
// offerButton,不遍历整个视图树)。
private func sbxFindAdam(_ value: Any, depth: Int,
                         visited: inout Set<ObjectIdentifier>) -> Int64 {
    if depth > 8 { return 0 }
    let mirror = Mirror(reflecting: value)
    if mirror.displayStyle == .collection && mirror.children.count > 64 {
        return 0 // 大数组(截图/评论等)不遍历,防 layout 热路径爆炸
    }
    let typeName = String(describing: mirror.subjectType)
    if depth > 0 {
        if typeName.hasSuffix("ViewController") ||
            typeName.contains("ViewController.") {
            return 0
        }
    }
    if mirror.displayStyle == .class {
        let oid = ObjectIdentifier(value as AnyObject)
        if visited.contains(oid) { return 0 }
        visited.insert(oid)
    }
    let isAdamType = typeName.contains("AdamId") || typeName.contains("AdamID")
    // 先扫本层子字段:AdamId 的 underlying / 标签含 adam 的数值。
    for child in mirror.children {
        let label = child.label ?? ""
        if isAdamType && (label == "underlyingAdamID" ||
                          label == "underlying" || label == "rawValue") {
            let found = sbxAdamFromNumber(child.value)
            if found > 0 { return found }
        }
        if label.lowercased().contains("adam") {
            let found = sbxAdamFromNumber(child.value)
            if found > 0 { return found }
            // adam 字段是 struct(AdamId 本体):递归进去找 underlying。
            let nested = sbxFindAdam(child.value, depth: depth + 1,
                                     visited: &visited)
            if nested > 0 { return nested }
        }
    }
    // 再递归其它子字段(跳过字符串/数值/日期等叶子与视图子树)。
    for child in mirror.children {
        let childType = String(describing: type(of: child.value))
        if childType == "String" || childType == "Int" ||
            childType == "Int64" || childType == "UInt64" ||
            childType == "Bool" || childType == "Double" ||
            childType == "Float" || childType == "Date" ||
            childType == "Data" || childType == "URL" {
            continue
        }
        // 子视图不递归:cell 的 subviews 数组等会爆炸且无 adamId;
        // offerButton 由调用方单独传入反射。
        if childType.contains("UIView") ||
            childType.contains("UILabel") ||
            childType.contains("UIButton") ||
            childType.contains("UIImage") ||
            childType.contains("UIColor") ||
            childType.contains("UIFont") {
            continue
        }
        let found = sbxFindAdam(child.value, depth: depth + 1,
                                visited: &visited)
        if found > 0 { return found }
    }
    if let superclassMirror = mirror.superclassMirror {
        // superclassMirror 的 children 即父类存储属性;
        // 直接对父类镜像做同样的两段扫描(借道 Any 包装不可行,
        // 故在此内联扫描父类子字段)。
        let superType = String(describing: superclassMirror.subjectType)
        if superType != "UIView" && superType != "UICollectionViewCell" &&
            superType != "NSObject" && superType != "UIResponder" &&
            superType != "UIControl" {
            for child in superclassMirror.children {
                let label = child.label ?? ""
                if label.lowercased().contains("adam") {
                    let found = sbxAdamFromNumber(child.value)
                    if found > 0 { return found }
                }
                let found = sbxFindAdam(child.value, depth: depth + 1,
                                        visited: &visited)
                if found > 0 { return found }
            }
        }
    }
    return 0
}

@_cdecl("SBXStoreAdamID")
public func SBXStoreAdamID(_ ptr: UnsafeMutableRawPointer?) -> Int64 {
    guard let ptr = ptr else { return 0 }
    let obj = Unmanaged<AnyObject>.fromOpaque(ptr).takeUnretainedValue()
    var visited = Set<ObjectIdentifier>()
    return sbxFindAdam(obj, depth: 0, visited: &visited)
}
