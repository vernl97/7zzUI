//
//  Binding+SetMembership.swift
//  7zzUI
//
//  Set membership as a Bool binding, for Toggles over a set.
//

import SwiftUI

extension Binding {
    /// Whether `element` is in a set-valued binding.
    subscript<Element>(member element: Element) -> Binding<Bool>
    where Value == Set<Element>, Element: Hashable {
        Binding<Bool>(
            get: { wrappedValue.contains(element) },
            set: { isOn in
                if isOn {
                    wrappedValue.insert(element)
                } else {
                    wrappedValue.remove(element)
                }
            })
    }
}
