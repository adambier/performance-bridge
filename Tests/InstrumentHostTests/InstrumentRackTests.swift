import XCTest
@testable import InstrumentHost

final class InstrumentRackTests: XCTestCase {
    private func instrument(_ code: UInt32) -> InstrumentID { InstrumentID(type: 1, subtype: code, manufacturer: 3, name: "Synth \(code)", maker: "Maker") }

    /// A setup with so many instruments on a device with eight outputs.
    private func rack(_ count: Int) -> InstrumentRack {
        var rack = InstrumentRack()
        for code in 0..<count { rack.add(instrument(UInt32(code)), sound: nil) { _ in 8 } }
        return rack
    }

    func testEachNewInstrumentIsChosenAndGetsTheNextFreePair() {
        var rack = rack(3)
        XCTAssertEqual(rack.instruments.map(\.firstOutput), [1, 3, 5])
        XCTAssertEqual(rack.selected?.instrument, instrument(2))
        rack.remove(rack.instruments[1].id)
        rack.add(instrument(7), sound: KeptSound(id: UUID(), state: Data([1]))) { _ in 8 }
        XCTAssertEqual(rack.instruments.map(\.firstOutput), [1, 5, 7], "on from the last one's")
        rack.add(instrument(8), sound: nil) { _ in 8 }
        XCTAssertEqual(rack.selected?.firstOutput, 3, "and then the first that is free")
        rack.add(instrument(9), sound: nil) { _ in 8 }
        XCTAssertEqual(rack.selected?.firstOutput, 3, "with every pair taken it shares the last one's")
        XCTAssertEqual(rack.instruments[2].state, Data([1]))
    }

    func testASecondCopyHasANumber() {
        var rack = rack(2)
        rack.add(instrument(0), sound: nil) { _ in 8 }
        XCTAssertEqual(rack.instruments.map { rack.names[$0.id] }, ["Synth 0", "Synth 1", "Synth 0 2"])
        rack.remove(rack.instruments[0].id)
        XCTAssertEqual(rack.instruments.map { rack.names[$0.id] }, ["Synth 1", "Synth 0"])
    }

    func testAnotherDevicesPairsAreNotTaken() {
        var rack = rack(1)
        rack.change(rack.instruments[0].id) { ($0.outputUID, $0.outputName, $0.firstOutput) = ("uid", "Interface", 5) }
        rack.add(instrument(1), sound: nil) { $0 == "uid" ? 64 : 2 }
        XCTAssertEqual(rack.selected?.outputUID, "uid")
        XCTAssertEqual(rack.selected?.outputName, "Interface")
        XCTAssertEqual(rack.selected?.firstOutput, 7)
        rack.add(instrument(2), sound: nil) { _ in nil }
        XCTAssertEqual(rack.selected?.firstOutput, 9 - 2, "a device that is away: the last one's pair")
    }

    func testAtMostEight() {
        var rack = rack(8)
        XCTAssertFalse(rack.hasRoom)
        XCTAssertNil(rack.add(instrument(9), sound: nil) { _ in 8 })
        XCTAssertEqual(rack.instruments.count, 8)
    }

    func testRemovingTheChosenOneChoosesItsNeighbor() {
        var rack = rack(3)
        let ids = rack.instruments.map(\.id)
        rack.select(ids[1])
        rack.remove(ids[1])
        XCTAssertEqual(rack.selectedID, ids[2])
        rack.remove(ids[2])
        XCTAssertEqual(rack.selectedID, ids[0])
        rack.remove(ids[0])
        XCTAssertNil(rack.selectedID)
        rack.select(ids[0])
        XCTAssertNil(rack.selectedID, "not one that is gone")
    }

    func testTheOutputAndKeyboardsOfTheLastInstrumentAreKept() throws {
        var rack = rack(1)
        let keys = KeyboardID(uniqueID: 1, name: "Keys")
        rack.change(rack.instruments[0].id) {
            $0.firstOutput = 5
            $0.setPlays(false, keys)
            $0.state = Data([1])
            $0.effects = [EffectSetup(effect: self.instrument(5))]
        }
        rack.remove(rack.instruments[0].id)
        var again = try PropertyListDecoder().decode(InstrumentRack.self, from: PropertyListEncoder().encode(rack))
        again.add(instrument(3), sound: nil) { _ in 8 }
        XCTAssertEqual(again.selected?.firstOutput, 5)
        XCTAssertEqual(again.selected?.excludes(keys), true)
        XCTAssertNil(again.selected?.state)
        XCTAssertEqual(again.selected?.effects, [])
    }

    func testTheBufferSizeIsEveryInstruments() {
        var rack = rack(2)
        rack.bufferSize = 256
        rack.add(instrument(3), sound: nil) { _ in 8 }
        rack.change(rack.instruments[0].id) { $0.bufferSize = 32 }
        XCTAssertEqual(rack.instruments.map(\.bufferSize), [256, 256, 256])
    }

    func testMoving() {
        var rack = rack(4)
        let ids = rack.instruments.map(\.id)
        rack.move(from: IndexSet(integer: 0), to: 3)
        XCTAssertEqual(rack.instruments.map(\.id), [ids[1], ids[2], ids[0], ids[3]])
        rack.move(from: IndexSet(integer: 3), to: 0)
        XCTAssertEqual(rack.instruments.map(\.id), [ids[3], ids[1], ids[2], ids[0]])
        rack.move(from: IndexSet(integer: 9), to: 0)
        XCTAssertEqual(rack.instruments.count, 4)
        XCTAssertEqual(rack.selectedID, ids[3], "the chosen one stays chosen")
    }

    private func inTemporaryFolder(_ body: (InstrumentSetupStore) throws -> Void) throws {
        let store = InstrumentSetupStore(folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: store.folder) }
        try FileManager.default.createDirectory(at: store.folder, withIntermediateDirectories: true)
        try body(store)
    }

    func testAnEarlierVersionsSetupBecomesTheFirstInstrumentAndItsFileStays() throws {
        try inTemporaryFolder { store in
            // As written by the version with one instrument.
            let id: [String: Any] = ["type": 1, "subtype": 2, "manufacturer": 3, "name": "Synth", "maker": "Maker"]
            let old: [String: Any] = ["instrument": id, "outputUID": "uid", "outputName": "Interface", "firstOutput": 3, "bufferSize": 128,
                                      "excludedKeyboards": [["uniqueID": 5, "name": "Keys"]], "state": Data([1, 2])]
            let data = try PropertyListSerialization.data(fromPropertyList: old, format: .binary, options: 0)
            try data.write(to: store.oldFile)
            var rack = try XCTUnwrap(try store.load())
            let setup = try XCTUnwrap(rack.selected)
            XCTAssertEqual(rack.instruments.count, 1)
            XCTAssertEqual(setup.instrument, InstrumentID(type: 1, subtype: 2, manufacturer: 3, name: "Synth", maker: "Maker"))
            XCTAssertEqual(setup.state, Data([1, 2]))
            XCTAssertEqual(setup.firstOutput, 3)
            XCTAssertEqual(rack.bufferSize, 128)
            XCTAssertTrue(setup.isActive)
            XCTAssertTrue(setup.excludes(KeyboardID(uniqueID: 9, name: "Keys")))
            rack.remove(setup.id)
            try store.save(rack)
            XCTAssertEqual(try store.load()?.instruments, [], "from now on the new file counts")
            XCTAssertEqual(try Data(contentsOf: store.oldFile), data)
        }
    }

    func testAnEarlierSetupWithNoInstrumentKeepsItsOutput() throws {
        try inTemporaryFolder { store in
            let old: [String: Any] = ["outputUID": "uid", "firstOutput": 5, "bufferSize": 256]
            try PropertyListSerialization.data(fromPropertyList: old, format: .binary, options: 0).write(to: store.oldFile)
            var rack = try XCTUnwrap(try store.load())
            XCTAssertEqual(rack.instruments, [])
            rack.add(instrument(1), sound: nil) { _ in 64 }
            XCTAssertEqual(rack.selected?.firstOutput, 5)
            XCTAssertEqual(rack.selected?.bufferSize, 256)
        }
    }

    func testAnUnreadableEarlierFileStaysWhereItIs() throws {
        try inTemporaryFolder { store in
            try Data([9]).write(to: store.oldFile)
            XCTAssertThrowsError(try store.load())
            XCTAssertEqual(try Data(contentsOf: store.oldFile), Data([9]))
        }
    }

    func testADamagedFileGivesASetupThatHoldsTogether() throws {
        var rack = rack(2)
        rack.select(rack.instruments[0].id)
        var file = try XCTUnwrap(PropertyListSerialization.propertyList(from: PropertyListEncoder().encode(rack), format: nil) as? [String: Any])
        let first = try XCTUnwrap((file["instruments"] as? [[String: Any]])?.first)
        file["instruments"] = [first, first]
        file["selectedID"] = UUID().uuidString
        file["tempo"] = ["beatsPerMinute": 9999.0]
        let read = try PropertyListDecoder().decode(InstrumentRack.self, from: PropertyListSerialization.data(fromPropertyList: file, format: .xml, options: 0))
        XCTAssertEqual(read.instruments.count, 1, "the same one twice")
        XCTAssertEqual(read.selectedID, read.instruments[0].id)
        XCTAssertEqual(read.tempo.beatsPerMinute, 400)
        XCTAssertThrowsError(try PropertyListDecoder().decode(InstrumentRack.self, from: PropertyListEncoder().encode(["a": 1])))
    }
}
