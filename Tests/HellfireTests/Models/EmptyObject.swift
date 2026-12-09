//
//  EmptyObject.swift
//  Hellfire
//
//  Created by Ed Hellyer on 1/6/24.
//

import Foundation
import Hellfire

struct EmptyObject: JSONSerializable {
    
    var propertyOne: Int?
    
    var propertyTwo: String?
    
    @OptionalDateCoding<ISO8601>
    var propertyThree: Date?
}
