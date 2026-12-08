//
//  Item.swift
//  Nudge
//
//  Created by NingAloha on 2026/12/9.
//

import Foundation
import SwiftData

@Model
final class Item {
    var timestamp: Date
    
    init(timestamp: Date) {
        self.timestamp = timestamp
    }
}
