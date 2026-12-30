import SwiftUI
import UIKit

/// Can select the initial query once when presented. Subsequent edits
/// retain the user's caret and selection.
struct PresentationSearchField: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    var accessibilityLabel: String? = nil
    var keyboardType: UIKeyboardType = .webSearch
    var textStyle: UIFont.TextStyle = .body
    var focusesOnPresentation = true
    var focusRequest: Int = 0
    var onFocusChanged: (Bool) -> Void = { _ in }
    var onSubmit: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> Field {
        let field = Field()
        field.text = text
        field.placeholder = placeholder
        field.accessibilityLabel = accessibilityLabel ?? placeholder
        field.font = .preferredFont(forTextStyle: textStyle)
        field.adjustsFontForContentSizeCategory = true
        field.textColor = .label
        field.keyboardType = keyboardType
        field.focusesOnPresentation = focusesOnPresentation
        field.returnKeyType = .go
        field.enablesReturnKeyAutomatically = true
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.inputAccessoryView = SearchKeyboardBar(field: field)
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        return field
    }

    func updateUIView(_ field: Field, context: Context) {
        let shouldFocus = context.coordinator.parent.focusRequest != focusRequest
        context.coordinator.parent = self
        if field.text != text, field.markedTextRange == nil || shouldFocus {
            field.text = text
            (field.inputAccessoryView as? SearchKeyboardBar)?.refresh()
        }
        if shouldFocus {
            DispatchQueue.main.async { [weak field] in
                guard let field, field.window != nil else { return }
                field.becomeFirstResponder()
            }
        }
    }

    final class Field: UITextField {
        var focusesOnPresentation = true
        private var didSelectInitialText = false
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard focusesOnPresentation, window != nil, !didSelectInitialText else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil, !self.didSelectInitialText else { return }
                if self.becomeFirstResponder() { self.selectInitialText() }
            }
        }

        func selectInitialText() {
            guard focusesOnPresentation, !didSelectInitialText, isFirstResponder else { return }
            didSelectInitialText = true
            selectedTextRange = textRange(from: beginningOfDocument, to: endOfDocument)
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: PresentationSearchField
        init(parent: PresentationSearchField) { self.parent = parent }
        @objc func changed(_ field: UITextField) {
            (field.inputAccessoryView as? SearchKeyboardBar)?.refresh()
            parent.text = field.text ?? ""
        }
        func textFieldDidBeginEditing(_ textField: UITextField) {
            parent.onFocusChanged(true)
            DispatchQueue.main.async { (textField as? Field)?.selectInitialText() }
        }
        func textFieldDidEndEditing(_ textField: UITextField) {
            parent.onFocusChanged(false)
        }
        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            guard textField.markedTextRange == nil else { return false }
            parent.onSubmit()
            return true
        }
    }
}
