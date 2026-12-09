import Foundation
import Testing
@testable import Hellfire

@Suite("JSONSerializable")
struct JSONSerializableTests {

    //MARK: - EmptyObject

    @Test("nil and {} decode types whose properties are all optional")
    func emptyObjectDecoding() throws {
        _ = try EmptyObject.initialize(jsonData: nil)
        _ = try EmptyObject.initialize(jsonData: Data("{}".utf8))
        #expect(try EmptyObject().toJSONString() == "{}")
    }

    //MARK: - Person

    @Test("Person decodes from file with custom keys and per-property date formats")
    func personDataDecoding() throws {
        let person = try Person.initialize(jsonData: try testData("Person", "json"))
        #expect(person.firstName == "Edward")
        #expect(person.lastName == "Hellyer")
        #expect(person.isAwesome == true)
        #expect(person.birthdate == Date(timeIntervalSince1970: 0))
        #expect(person.appointmentTime == Date(timeIntervalSince1970: 1_577_915_100))
        #expect(person.someOtherDate == Date(timeIntervalSince1970: 1_677_866_400))
    }

    @Test("Person decodes from a dictionary")
    func personDictionaryDecoding() throws {
        let person = try Person(dictionary: ["first_Name": "Edward",
                                             "last_Name": "Hellyer",
                                             "a_fantastic_person": true,
                                             "birthdate": "1970-01-01",
                                             "apt_time": "2020-01-01T21:45:00-0000",
                                             "someOtherDate": "2023-03-03T18:00:00"])
        #expect(person.firstName == "Edward")
        #expect(person.isAwesome == true)
    }

    @Test("Arrays decode with their element's configuration")
    func personArrayDecoding() throws {
        let people = try [Person].initialize(jsonData: try testData("PersonArray", "json"))
        #expect(people.first?.firstName == "Edward")
        #expect(people.first?.appointmentTime != nil)
        #expect(try [Person].initialize(jsonData: nil).isEmpty)
    }

    @Test("Person round-trips through JSON data, string and dictionary")
    func personRoundTrip() throws {
        let person = Person(firstName: "Ed",
                            lastName: "Hellyer",
                            isAwesome: nil,
                            birthdate: Date(timeIntervalSince1970: 86_400),
                            appointmentTime: Date(timeIntervalSince1970: 1_703_998_800),
                            someOtherDate: nil)

        let decoded = try Person.initialize(jsonData: try person.toJSONData())
        #expect(decoded.birthdate == person.birthdate)
        #expect(decoded.appointmentTime == person.appointmentTime)
        #expect(decoded.someOtherDate == nil)

        let object = try person.toJSONObject()
        #expect(object["birthdate"] as? String == "1970-01-02")
        #expect(object["someOtherDate"] == nil, "nil optional dates are omitted")
        #expect(try person.toJSONString().contains("\"first_Name\":\"Ed\""))
    }

    @Test("Array encoding works and arrays cannot become dictionaries")
    func arrayEncoding() throws {
        let people = [Person(firstName: "Ed", lastName: "Hellyer", birthdate: Date()),
                      Person(firstName: "Jamie", lastName: "Hellyer", isAwesome: true, birthdate: Date())]
        let data = try people.toJSONData()
        #expect(try [Person].initialize(jsonData: data).count == 2)
        #expect(throws: JSONSerializableError.encodingError.self) {
            _ = try people.toJSONObject()
        }
    }

    @Test("Nested models decode")
    func companyDecoding() throws {
        let company = try Company.initialize(jsonData: try testData("Company", "json"))
        let person = try #require(company.employees.first)
        #expect(person.firstName == "Edward")
        #expect(person.appointmentTime != nil)
    }

    @Test("Product response decodes ISO 8601 fractional dates")
    func productResponse() throws {
        let products = try [ProductElement].initialize(jsonData: try testData("ProductsResponse", "json"))
        let product = try #require(products.first)
        #expect(product.creationAt == Date(timeIntervalSince1970: 1_705_363_623))
    }

    @Test("Wrappers inside a nested container decode, and an explicit null optional date is nil")
    func userContainer() throws {
        struct UserContainer: JSONSerializable {
            var user: User
        }
        struct User: JSONSerializable {
            let name: String
            @DateCoding<YMD> var dob: Date
            @OptionalDateCoding<ISO8601> var dod: Date?
            @DateCoding<ISO8601> var joinedAt: Date
        }

        let container = try UserContainer.initialize(jsonData: try testData("UserContainer", "json"))
        #expect(container.user.name == "John")
        #expect(container.user.dod == nil)
        #expect(container.user.joinedAt == Date(timeIntervalSince1970: 1_334_212_140))
    }

    //MARK: - Errors

    @Test("Decoding errors describe the failing key path", arguments: [
        (#"{"last_Name":"x","birthdate":"1970-01-01"}"#, "first_Name"),
        (#"{"first_Name":1,"last_Name":"x","birthdate":"1970-01-01"}"#, "first_Name"),
        (#"{"first_Name":"x","last_Name":"x","birthdate":"01/01/1970"}"#, "birthdate"),
        (#"{"first_Name":"#, "malformed")
    ])
    func decodingErrors(json: String, expectedFragment: String) throws {
        do {
            _ = try Person.initialize(jsonData: Data(json.utf8))
            Issue.record("Expected a decoding error")
        } catch let error as JSONSerializableError.decodingError {
            if expectedFragment != "malformed" {
                #expect(error.description.contains(expectedFragment))
            }
        }
    }

    @Test("Defect 10: toJSONObject on a fragment throws instead of crashing")
    func fragmentToJSONObject() {
        #expect(throws: JSONSerializableError.encodingError.self) {
            _ = try HTTPMethod.get.toJSONObject()
        }
    }

    @Test("Defect 10: toJSONString never force-unwraps (non-ASCII and escaped content)")
    func toJSONStringUnicode() throws {
        struct Note: JSONSerializable { let text: String }
        let string = try Note(text: "héllo 🔥 \u{0000}").toJSONString()
        #expect(string.contains("🔥"))
    }

    @Test("codingUserInfo is passed to the decoder")
    func codingUserInfo() throws {
        struct Echo: JSONSerializable {
            static let key = CodingUserInfoKey(rawValue: "echo")!
            let value: String
            init(from decoder: any Decoder) throws {
                value = decoder.userInfo[Echo.key] as? String ?? "missing"
            }
            func encode(to encoder: any Encoder) throws {}
        }
        #expect(try Echo.initialize(jsonData: Data("{}".utf8), codingUserInfo: [Echo.key: "hi"]).value == "hi")
    }
}

@Suite("Date coding")
struct DateCodingTests {

    private static let referenceDate = Date(timeIntervalSince1970: 1_714_571_100) // 2024-05-01T13:45:00Z

    //MARK: - Catalog round trips

    struct FormatCase: Sendable, CustomTestStringConvertible {
        let name: String
        let strategy: DateCodingStrategy
        let encoded: String
        var testDescription: String { name }
    }

    @Test("Each built-in format encodes the expected JSON and decodes it back", arguments: [
        FormatCase(name: "ISO8601", strategy: ISO8601.strategy, encoded: #""2024-05-01T13:45:00Z""#),
        FormatCase(name: "ISO8601Fractional", strategy: ISO8601Fractional.strategy, encoded: #""2024-05-01T13:45:00.000Z""#),
        FormatCase(name: "ISO8601Milliseconds", strategy: ISO8601Milliseconds.strategy, encoded: #""2024-05-01T13:45:00.000Z""#),
        FormatCase(name: "ISO8601NoTimeZone", strategy: ISO8601NoTimeZone.strategy, encoded: #""2024-05-01T13:45:00""#),
        FormatCase(name: "RFC1123", strategy: RFC1123.strategy, encoded: #""Wed, 01 May 2024 13:45:00 GMT""#),
        FormatCase(name: "EpochSeconds", strategy: EpochSeconds.strategy, encoded: "1714571100"),
        FormatCase(name: "EpochMilliseconds", strategy: EpochMilliseconds.strategy, encoded: "1714571100000"),
        FormatCase(name: "HellfireDefault", strategy: HellfireDefaultDate.strategy, encoded: #""2024-05-01T13:45:00+0000""#),
    ])
    func roundTrip(_ format: FormatCase) throws {
        let configuration = JSONCoderConfiguration(dateStrategy: format.strategy)
        let encoded = try configuration.makeEncoder().encode([Self.referenceDate])
        #expect(String(decoding: encoded, as: UTF8.self) == "[\(format.encoded)]")
        let decoded = try configuration.makeDecoder().decode([Date].self, from: encoded)
        #expect(decoded == [Self.referenceDate])
    }

    @Test("YMD encodes the UTC calendar date")
    func ymd() throws {
        #expect(YMD.strategy.string(from: Self.referenceDate) == "2024-05-01")
        #expect(YMD.strategy.date(from: "2024-05-01") == Date(timeIntervalSince1970: 1_714_521_600))
    }

    @Test("ISO 8601 decoding accepts Z, +00:00, -0000 and fractional forms")
    func iso8601Variants() {
        for string in ["2024-05-01T13:45:00Z", "2024-05-01T13:45:00+00:00", "2024-05-01T13:45:00-0000", "2024-05-01T14:45:00+01:00"] {
            #expect(ISO8601.strategy.date(from: string) == Self.referenceDate, "\(string)")
        }
        #expect(ISO8601Fractional.strategy.date(from: "2024-05-01T13:45:00.250Z") == Self.referenceDate.addingTimeInterval(0.25))
    }

    @Test("firstMatching decodes with any listed strategy and encodes with the first")
    func firstMatching() {
        let strategy = DateCodingStrategy.firstMatching([.format("yyyy-MM-dd"), .iso8601, .secondsSince1970])
        #expect(strategy.date(from: "2024-05-01") != nil)
        #expect(strategy.date(from: "2024-05-01T13:45:00Z") == Self.referenceDate)
        #expect(strategy.date(from: 1_714_571_100) == Self.referenceDate)
        #expect(strategy.string(from: Self.referenceDate) == "2024-05-01")
        #expect(strategy.date(from: "nope") == nil)
    }

    //MARK: - Defect 9: locale-independent parsing

    @Test("Formatters are POSIX/Gregorian so device region, calendar and 12-hour settings cannot break parsing")
    func posixFormatters() {
        let formatter = DateFormatterCache.formatter(format: "yyyy-MM-dd'T'HH:mm:ssZ", timeZone: .gmt)
        #expect(formatter.locale.identifier == "en_US_POSIX")
        #expect(formatter.calendar.identifier == .gregorian)
        #expect(formatter.timeZone == .gmt)

        // The 4.x formatter used the device locale; under a Buddhist calendar it reads 2024 as Buddhist era 2024 (= 1481 CE).
        let legacy = DateFormatter()
        legacy.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZ"
        legacy.locale = Locale(identifier: "th_TH@calendar=buddhist")
        legacy.calendar = Calendar(identifier: .buddhist)
        #expect(legacy.date(from: "2024-05-01T13:45:00+0000") != Self.referenceDate)
        #expect(HellfireDefaultDate.strategy.date(from: "2024-05-01T13:45:00+0000") == Self.referenceDate)
    }

    //MARK: - Optional wrapper semantics

    struct Event: JSONSerializable, Equatable {
        @OptionalDateCoding<YMD> var day: Date?
    }

    struct LenientEvent: JSONSerializable {
        @LenientOptionalDateCoding<YMD> var day: Date?
    }

    @Test("Missing key and null decode as nil")
    func optionalMissingAndNull() throws {
        #expect(try Event.initialize(jsonData: Data("{}".utf8)).day == nil)
        #expect(try Event.initialize(jsonData: Data(#"{"day":null}"#.utf8)).day == nil)
    }

    @Test("Defect 9: a malformed optional date throws instead of silently becoming nil")
    func optionalMalformedThrows() {
        #expect(throws: JSONSerializableError.decodingError.self) {
            _ = try Event.initialize(jsonData: Data(#"{"day":"01/05/2024"}"#.utf8))
        }
    }

    @Test("The lenient wrapper opts back into nil for malformed dates")
    func lenient() throws {
        #expect(try LenientEvent.initialize(jsonData: Data(#"{"day":"01/05/2024"}"#.utf8)).day == nil)
        #expect(try LenientEvent.initialize(jsonData: Data(#"{"day":"2024-05-01"}"#.utf8)).day != nil)
    }

    @Test("nil optional dates are omitted when encoding")
    func optionalOmitted() throws {
        #expect(try Event(day: nil).toJSONString() == "{}")
        #expect(try Event(day: Self.referenceDate).toJSONString() == #"{"day":"2024-05-01"}"#)
    }

    @Test("A one-line custom format works as a wrapper argument")
    func customFormat() throws {
        enum DayMonthYear: DateFormat { static let strategy = DateCodingStrategy.format("dd/MM/yyyy") }
        struct Invoice: JSONSerializable { @DateCoding<DayMonthYear> var issued: Date }

        let invoice = try Invoice.initialize(jsonData: Data(#"{"issued":"01/05/2024"}"#.utf8))
        #expect(try invoice.toJSONString() == #"{"issued":"01\/05\/2024"}"#)
    }

    //MARK: - Per-model configuration

    @Test("A model can override its coder configuration (date strategy and snake case keys)")
    func modelConfiguration() throws {
        struct Ticket: JSONSerializable {
            static var coderConfiguration: JSONCoderConfiguration {
                JSONCoderConfiguration(dateStrategy: .millisecondsSince1970, keyStrategy: .snakeCase, outputFormatting: .sortedKeys)
            }
            let issuedAt: Date
            let seatNumber: Int
        }

        let ticket = try Ticket.initialize(jsonData: Data(#"{"issued_at":1714571100000,"seat_number":12}"#.utf8))
        #expect(ticket.issuedAt == Self.referenceDate)
        #expect(try ticket.toJSONString() == #"{"issued_at":1714571100000,"seat_number":12}"#)
        #expect(try [ticket].toJSONString() == #"[{"issued_at":1714571100000,"seat_number":12}]"#)
    }

    @Test("TransientCoding encodes the wrapped value at the current level")
    func transientCoding() throws {
        struct Wrapper: JSONSerializable { @TransientCoding var name: String }
        #expect(try Wrapper(name: "x").toJSONString() == #"{"name":"x"}"#)
    }
}
