// Linux only. Host.swift supplies the existing PencilKit doubles. A paper
// node starts detached with empty bounds. Tests drive window and layout.
import Foundation

@MainActor public class UIView {
    enum Sizing { case flexibleWidth, flexibleHeight }
    var autoresizingMask: [Sizing] = []
    var backgroundColor: UIColor?
    var isHidden = false
    var isUserInteractionEnabled = true
    enum Direction { case leftToRight, rightToLeft }
    var effectiveUserInterfaceLayoutDirection = Direction.leftToRight
    weak var superview: UIView?
    var attached = false { didSet { notifyWindow() } }
    var window: UIView? { attached ? self : superview?.window }
    var subviews: [UIView] = []
    var bounds: CGRect { CGRect(origin: .zero, size: frame.size) }
    var frame: CGRect {
        didSet {
            for child in subviews {
                var rect = child.frame
                if child.autoresizingMask.contains(.flexibleWidth) { rect.size.width = frame.width }
                if child.autoresizingMask.contains(.flexibleHeight) { rect.size.height = frame.height }
                child.frame = rect
            }
            layoutSubviews()
        }
    }
    init(frame: CGRect) { self.frame = frame }
    func addSubview(_ child: UIView) {
        precondition(child.superview == nil)
        child.superview = self
        subviews.append(child)
        child.notifyWindow()
    }
    private func notifyWindow() {
        didMoveToWindow()
        for child in subviews { child.notifyWindow() }
    }
    func removeFromSuperview() {
        superview?.subviews.removeAll { $0 === self }
        superview = nil
        notifyWindow()
    }
    func resignFirstResponder() {}
    func makeFirstResponder(_ unused: UIView?) { fatalError("AppKit only") }
    func didMoveToWindow() {}
    func layoutSubviews() {}
}

typealias NativePlatformView = UIView
public class ExactNativeSafeArea {}
let exactPackageViews: [String: ExactNativeFactory] = [:]
enum Formas { static func made(_ view: UIView, by module: ExactModule) {} }
let nativeEventCallback: ExactNativeEventFn = { _, _, _, _, _ in }
let nativeReplyCallback: ExactNativeReplyFn = { _, _, _, _, _, _ in }
extension ExactNativeEvents {
    convenience init() { self.init(fn: nativeEventCallback, ctx: nil, nonce: 0) }
}

// Resolve the real module-side ABI functions in-process instead of dlopen.
// This cannot establish what a particular Apple executable loaded.
struct NativeTable {
    let roster = ExactNativeViewABI.roster.mapValues { ["snapshot": $0.snapshot] as [String: Any] }
    let create = ExactNativeViewABI.create
    let createView = Optional(ExactNativeViewABI.createView)
    let platformView = ExactNativeViewABI.platformView
    let setProps = ExactNativeViewABI.setProps
    let destroy = ExactNativeViewABI.destroy
    let snapshot: Bool? = nil
}
struct NativeFailure: Error { let state, message: String }
final class WeakNatives {
    weak var value: NativeViews?
    init(_ v: NativeViews) { value = v }
}
enum NativeProcess {
    static var table: Result<NativeTable, NativeFailure>? = .success(NativeTable())
    static var next: UInt32 = 1
    static var owners: [UInt32: WeakNatives] = [:], retired: [UInt32: WeakNatives] = [:]
    static func set(_ nonce: UInt32, _ value: UInt32?) {}
}
struct Presenter {
    var keyViewLoopStale = false
    let ownerTerms = (nativeTerms: [UInt32: Bool](), unused: false)
    func afterBatch(_ work: () -> Void) { fatalError("Folio is not a first-frame factory") }
}
@MainActor final class NodeView: UIView {
    let id: UInt32
    var props = [String: String]()
    var presenter: Presenter?
    init(_ id: UInt32) { self.id = id; super.init(frame: .zero) }
    func contentBox() -> CGRect { bounds }
}

// The methods in Attachment.swift are extracted unchanged from Exact.
// No virtual list, first-frame exemption, controller or safe-area override.
@MainActor final class NativeViews {
    private let owner: FolioInkModule
    init(_ owner: FolioInkModule) { self.owner = owner }
    var entries = [UInt32: NativeEntry]()
    var gateOpen = false, activationRan = false
    let firstFrameTags = Set(ExactNativeViewABI.roster.filter { $0.value.firstFrame }.keys)
    var holds: ((NodeView) -> Bool)?
    var measured: ((String, TimeInterval) -> Void)?
    var made = 0
    func table() -> Result<NativeTable, NativeFailure> { NativeProcess.table! }
    func module(_ table: NativeTable) -> Result<UnsafeMutableRawPointer, NativeFailure> {
        .success(Unmanaged.passUnretained(owner).toOpaque())
    }
    func log(_ line: String) {}
    func canReuse(_ name: String) -> Bool { false }
    func mountView(_ entry: NativeEntry, table: NativeTable) {
        guard let owner = entry.owner, let view = entry.view else { preconditionFailure() }
        owner.addSubview(view)
    }
    func releaseSafeArea(_ entry: NativeEntry) {}
    func ownsFocus(_ entry: NativeEntry) -> Bool { false }
    func syncSafeArea(_ owner: NodeView, terms: Bool) { fatalError("no safe area override") }
}
