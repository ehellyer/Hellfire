//
//  ProductElement.swift
//  Hellfire
//
//  Created by Ed Hellyer on 1/7/24.
//

import Foundation
import Hellfire

struct ProductElement: JSONSerializable {
    
    let id: Int?
    let title: String?
    let price: Double?
    let description: String?
    let images: [String]
    
    @OptionalDateCoding<ISO8601Fractional>
    var creationAt: Date?
    
    @OptionalDateCoding<ISO8601Fractional>
    var updatedAt: Date?
    
    let category: Category
}

struct Category: JSONSerializable {
    let id: Int?
    let name: String
    let image: String?
    let creationAt: String?
    let updatedAt: String?
}
