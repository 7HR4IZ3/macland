// AX role (subrole) → protocol kind and variant, and AX actions → NodeAction bits
// (docs/semantic-streaming.md). Same table as the Kotlin mock host's AxDump.kindOf.

import MLProtocol

public enum RoleMap {
    public static func kind(role: String, subrole: String?, hasChildren: Bool, needsPixels: Bool) -> (MLKind, UInt32) {
        switch role {
        case "AXWindow":
            return subrole == "AXDialog" || subrole == "AXSystemDialog"
                ? (.modal, UInt32(MLModalVariant.dialog.rawValue)) : (.window, 0)
        case "AXSheet": return (.modal, UInt32(MLModalVariant.sheet.rawValue))
        case "AXPopover": return (.modal, UInt32(MLModalVariant.popover.rawValue))
        case "AXToolbar": return (.toolbar, 0)
        case "AXButton":
            let v: MLButtonVariant
            switch subrole {
            case "AXCloseButton": v = .close
            case "AXMinimizeButton": v = .minimize
            case "AXZoomButton", "AXFullScreenButton": v = .zoom
            case "AXHelpButton": v = .help
            default: v = .unspecified
            }
            return (.button, UInt32(v.rawValue))
        case "AXCheckBox", "AXSwitch": return (.toggle, 0)
        case "AXRadioButton": return (subrole == "AXTabButton" ? .tab : .radio, 0)
        case "AXPopUpButton", "AXMenuButton": return (.popup, 0)
        case "AXComboBox": return (.comboBox, 0)
        case "AXTextField": return (subrole == "AXSecureTextField" ? .secureField : .textField, 0)
        case "AXSecureTextField": return (.secureField, 0)
        case "AXTextArea": return (.textArea, 0)
        case "AXStaticText": return (.text, 0)
        case "AXHeading": return (.text, UInt32(MLTextVariant.heading.rawValue))
        case "AXLink": return (.link, 0)
        case "AXImage": return (needsPixels ? .opaque : .image, 0)
        case "AXList": return (.list, 0)
        case "AXTable": return (.table, 0)
        case "AXOutline": return (.outline, 0)
        case "AXRow": return (.row, 0)
        case "AXCell": return (.cell, 0)
        case "AXTabGroup": return (.tabs, 0)
        case "AXSlider": return (.slider, 0)
        case "AXIncrementor", "AXStepper": return (.stepper, 0)
        case "AXProgressIndicator", "AXBusyIndicator", "AXLevelIndicator": return (.progress, 0)
        case "AXScrollArea": return (.scroll, 0)
        case "AXSplitGroup": return (.split, 0)
        case "AXColumn", "AXGroup", "AXLayoutArea", "AXLayoutItem", "AXSplitter", "AXScrollBar", "AXValueIndicator", "AXRadioGroup":
            return (.group, 0)
        case "AXWebArea": return (.webArea, 0)
        case "AXMenuBar": return (.menuBar, 0)
        case "AXMenu": return (.menu, 0)
        case "AXMenuItem", "AXMenuBarItem": return (.menuItem, 0)
        case "AXDisclosureTriangle": return (.disclosure, 0)
        default: return (hasChildren ? .group : .opaque, 0)
        }
    }

    public static let textKinds: Set<MLKind> = [.textField, .textArea, .comboBox]

    /// AX action names → NodeAction bits; anything else is kept as a custom action (`custom` out-param).
    public static func actions(_ axActions: [String], kind: MLKind, custom: inout [String]) -> NodeActions {
        var bits: NodeActions = []
        for a in axActions {
            switch a {
            case "AXPress": bits.insert(.press)
            case "AXIncrement": bits.insert(.increment)
            case "AXDecrement": bits.insert(.decrement)
            case "AXShowMenu": bits.insert(.showMenu)
            case "AXConfirm": bits.insert(.confirm)
            case "AXCancel": bits.insert(.cancel)
            case "AXRaise": bits.insert(.raise)
            case "AXPick": bits.insert(.pick)
            case "AXScrollToVisible": bits.insert(.scrollToVisible)
            case "AXOpen": bits.insert(.open)
            default:
                // Named custom actions (e.g. "Name:Archive\nTarget:…") are worth exposing; private ones aren't.
                if !a.hasPrefix("AX") && custom.count < 8 { custom.append(a) }
            }
        }
        if textKinds.contains(kind) { bits.formUnion([.setValue, .focus]) }
        if kind == .row || kind == .tab || kind == .cell { bits.insert(.select) }
        if kind == .toggle || kind == .radio { bits.insert(.press) }
        if kind == .slider { bits.insert(.setValue) }
        return bits
    }
}
